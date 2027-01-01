// HILA producción: puente de administración. No credenciales de servicio.
const QA_PROJECT='https://unzkrabfiwbwovsjsbyj.supabase.co';
function config(env){
 const SITE=env.HILA_PROD_SITE_ORIGIN||'', SB=env.HILA_PROD_SUPABASE_URL||'';
 if(!/^https:\/\/[a-z0-9.-]+$/.test(SITE)||SITE==='https://hila-3xn.pages.dev'||!/^https:\/\/[a-z0-9]{20}\.supabase\.co$/.test(SB)||SB===QA_PROJECT)return null;
 return {SITE,SB};
}
const UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const reply=(status,obj)=>new Response(JSON.stringify(obj),{status,headers:{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store','X-Robots-Tag':'noindex','X-Content-Type-Options':'nosniff','Referrer-Policy':'no-referrer'}});
const fail=(s,error)=>reply(s,{ok:false,error});
export async function onRequest({request,env}){
 const conf=config(env);if(!conf)return fail(503,'Configuración de producción pendiente.');const {SITE,SB}=conf;
 if(request.method!=='POST')return fail(405,'Método no permitido');
 if(new URL(request.url).origin!==SITE||request.headers.get('Origin')!==SITE)return fail(403,'Origen no autorizado');
 const key=env.HILA_PROD_SUPABASE_PUBLISHABLE_KEY||'';
 if(!/^sb_publishable_[A-Za-z0-9_-]+$/.test(key))return fail(503,'Configura HILA_PROD_SUPABASE_PUBLISHABLE_KEY en Cloudflare.');
 if(!request.headers.get('content-type')?.toLowerCase().startsWith('application/json'))return fail(415,'Se requiere JSON');
 try{
  const reader=request.body?.getReader();if(!reader)return fail(400,'Solicitud inválida');
  let size=0,raw='';const dec=new TextDecoder();for(;;){const {done,value}=await reader.read();if(done)break;size+=value.byteLength;if(size>2048){await reader.cancel();return fail(400,'Solicitud inválida');}raw+=dec.decode(value,{stream:true});}
  let b;try{b=JSON.parse(raw+dec.decode());}catch{return fail(400,'Solicitud inválida');}
  if(!b||typeof b!=='object'||Array.isArray(b))return fail(400,'Solicitud inválida');
  const base={'apikey':key,'Content-Type':'application/json'};
  const send=(path,body,headers=base,timeout=10000)=>fetch(SB+path,{method:'POST',headers,body:JSON.stringify(body),redirect:'error',cache:'no-store',signal:AbortSignal.timeout(timeout)});
  if(b.accion==='login'){
   if(Object.keys(b).length!==3||typeof b.email!=='string'||b.email.length>254||!b.email.includes('@')||typeof b.password!=='string'||b.password.length<8||b.password.length>256)return fail(400,'Completa tus credenciales.');
   const r=await send('/auth/v1/token?grant_type=password',{email:b.email,password:b.password});
   if(!r.ok)return fail(r.status===429?429:401,'No se pudo iniciar sesión.');
   const d=await r.json(),token=d.access_token;
   if(typeof token!=='string'||token.length>8192)return fail(502,'Sesión inválida');
   // No entregar token a cuentas no autorizadas.
   const auth={...base,Authorization:'Bearer '+token};
   const p=await send('/rest/v1/rpc/hila_manager_panel',{},auth);
   if(!p.ok){await send('/auth/v1/logout?scope=local',{},auth).catch(()=>{});return fail(403,'Cuenta sin acceso a HILA Manager o instalación pendiente.');}
   const data=await p.json();if(data?.ok!==true||data.ambiente!=='produccion')return fail(403,'Acceso no autorizado');
   return reply(200,{...data,token});
  }
  const bearer=request.headers.get('Authorization')||'';
  if(!/^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(bearer)||bearer.length>8199)return fail(401,'Inicia sesión nuevamente.');
  const auth={...base,Authorization:bearer};
  if(b.accion==='diagnostico_mp'&&Object.keys(b).length===1){
   // Authenticate the operator before using the private server-to-server key.
   const p=await send('/rest/v1/rpc/hila_manager_experiencias',{},auth);
   if(!p.ok)return fail(p.status===401?401:p.status===403?403:502,'No se pudo autorizar el diagnóstico.');
   const verified=await p.json();
   if(verified?.ok!==true||verified.ambiente!=='produccion')return fail(403,'Acceso no autorizado.');
   const shared=env.HILA_PROD_EDGE_KEY||'';
   if(shared.length<40)return fail(503,'Falta configurar HILA_PROD_EDGE_KEY en Cloudflare.');
   const edge=await fetch(SB+'/functions/v1/hila-pagos-prod',{method:'POST',headers:{...base,'x-hila-internal-key':shared},body:JSON.stringify({accion:'diagnostico'}),redirect:'error',cache:'no-store',signal:AbortSignal.timeout(22000)});
   if(!edge.ok)return fail(502,'No se validó la conexión con Mercado Pago (función HTTP '+edge.status+'). Revisa las credenciales y la configuración de Supabase.');
   const d=await edge.json();
   if(d?.ok!==true||d.ambiente!=='produccion'||d.mercado_pago_conectado!==true||d.cuenta_mexico!==true||d.orden_creada!==false||d.cobro_real!==false||typeof d.creacion_ordenes_habilitada!=='boolean')return fail(502,'Respuesta de diagnóstico inválida.');
   return reply(200,{ok:true,ambiente:'produccion',mercado_pago_conectado:true,cuenta_mexico:true,creacion_ordenes_habilitada:d.creacion_ordenes_habilitada,orden_creada:false,cobro_real:false});
  }
  if(['diagnostico_correos','prueba_correo'].includes(b.accion)&&Object.keys(b).length===1){
   const p=await send('/rest/v1/rpc/hila_manager_experiencias',{},auth);
   if(!p.ok)return fail(p.status===401?401:p.status===403?403:502,'No se pudo autorizar la operación.');
   const v=await p.json();if(v?.ok!==true||v.ambiente!=='produccion')return fail(403,'Acceso no autorizado.');
   const shared=env.HILA_PROD_EDGE_KEY||'';if(shared.length<40)return fail(503,'Configuración privada pendiente.');
   const prueba=b.accion==='prueba_correo';
   const edge=await fetch(SB+'/functions/v1/hila-correos-prod',{method:'POST',headers:{...base,'x-hila-internal-key':shared},body:JSON.stringify(prueba?{accion:'prueba',confirmacion:'ENVIAR_PRUEBA'}:{accion:'diagnostico'}),redirect:'error',cache:'no-store',signal:AbortSignal.timeout(25000)});
   if(!edge.ok)return fail(502,prueba?'Resend no confirmó la prueba. Revisa la función, sus secretos y el panel de Resend antes de repetir.':'No se pudo verificar la función de correos. Revisa su despliegue y secretos.');
   const d=await edge.json();if(d?.ok!==true||d.ambiente!=='produccion')return fail(502,'Respuesta inválida.');
   if(prueba){if(d.prueba_aceptada!==true||d.cobro_real!==false||d.datos_reales!==false)return fail(502,'Respuesta de prueba inválida.');return reply(200,{ok:true,prueba_aceptada:true});}
   if(!['clave_configurada','destinatario_prueba_configurado','despacho_habilitado'].every(k=>typeof d[k]==='boolean')||!['pendientes','aceptados','revision'].every(k=>Number.isSafeInteger(d[k])&&d[k]>=0))return fail(502,'Respuesta inválida.');
   return reply(200,{ok:true,clave_configurada:d.clave_configurada,destinatario_prueba_configurado:d.destinatario_prueba_configurado,despacho_habilitado:d.despacho_habilitado,pendientes:d.pendientes,aceptados:d.aceptados,revision:d.revision});
  }
  if(b.accion==='reembolso_total'){
   const keys=['accion','reserva_id','importe_centavos','operacion'];
   if(Object.keys(b).length!==keys.length||!keys.every(k=>Object.hasOwn(b,k))||!UUID.test(b.reserva_id||'')||!Number.isSafeInteger(b.importe_centavos)||b.importe_centavos<=0||!['consultar','iniciar'].includes(b.operacion))return fail(400,'Revisa los datos del reembolso.');
   const shared=env.HILA_PROD_EDGE_KEY||'';if(shared.length<40)return fail(503,'Configuración privada pendiente.');
   const p=await send('/rest/v1/rpc/hila_manager_reembolso_prod',{p_reserva_id:b.reserva_id,p_importe_centavos:b.importe_centavos,p_accion:b.operacion},auth);
   if(!p.ok)return fail(p.status===401?401:p.status===403?403:502,'No se pudo autorizar el reembolso.');
   const d=await p.json();if(d?.ok!==true)return fail(409,d?.error||'Reembolso no disponible.');if(d.ambiente!=='produccion'||d.importe_centavos!==b.importe_centavos)return fail(502,'Respuesta inválida.');
   if(d.estado==='elegible'||d.estado==='confirmado')return reply(200,d);
   if(!UUID.test(d.id||'')||!['preparado','solicitado'].includes(d.estado))return fail(502,'Caso inválido.');
   const e=await send('/functions/v1/hila-reembolsos-prod',{id:d.id,accion:b.operacion},{...base,'x-hila-internal-key':shared},45000);
   const v=await e.json();if(!e.ok||v?.ok!==true)return fail(502,v?.error||'No se pudo verificar. Consulta estado antes de repetir.');
   if(v.ambiente!=='produccion'||v.importe_centavos!==b.importe_centavos||!['preparado','revision','confirmado'].includes(v.estado))return fail(502,'Respuesta inválida.');
   return reply(200,v);
  }
  let path,body;
  if(b.accion==='panel'&&Object.keys(b).length===1){path='/rest/v1/rpc/hila_manager_panel';body={};}
  else if(b.accion==='asistencia'&&Object.keys(b).length===2&&UUID.test(b.reserva_id||'')){path='/rest/v1/rpc/hila_manager_asistencia_prod';body={p_reserva_id:b.reserva_id};}
  else if(['consultar','exportar'].includes(b.accion)&&Object.keys(b).length===2&&UUID.test(b.participante_id||'')){path='/rest/v1/rpc/hila_manager_ficha_prod';body={p_participante_id:b.participante_id,p_accion:b.accion};}
  else if(b.accion==='reporte'){
   const fields=['accion','experiencia','desde','hasta','estado','incluir_fichas'],date=/^\d{4}-\d{2}-\d{2}$/;
   if(Object.keys(b).length!==fields.length||!fields.every(k=>Object.hasOwn(b,k))||(b.experiencia!==null&&!['vf','col','rap','kay'].includes(b.experiencia))||![b.desde,b.hasta].every(v=>v===null||(typeof v==='string'&&date.test(v)))||(b.desde&&b.hasta&&b.desde>b.hasta)||!['todos','completos','pendientes'].includes(b.estado)||typeof b.incluir_fichas!=='boolean')return fail(400,'Revisa los filtros del reporte.');
   path='/rest/v1/rpc/hila_manager_reporte_prod';body={p_experiencia:b.experiencia,p_desde:b.desde,p_hasta:b.hasta,p_estado:b.estado,p_incluir_fichas:b.incluir_fichas};
  }
  else if(b.accion==='experiencias'&&Object.keys(b).length===1){path='/rest/v1/rpc/hila_manager_experiencias';body={};}
  else if(b.accion==='publicaciones'&&Object.keys(b).length===1){path='/rest/v1/rpc/hila_manager_publicaciones';body={};}
  else if(b.accion==='publicar_plan'&&Object.keys(b).length===3&&UUID.test(b.id||'')&&Number.isInteger(b.revision)&&b.revision>=1){path='/rest/v1/rpc/hila_manager_publicar_plan';body={p_id:b.id,p_revision:b.revision};}
  else if(b.accion==='guardar_salida'){
   const fields=['accion','id','revision','salida_base_id','experiencia_id','fecha_salida','fecha_regreso','precio_centavos','capacidad','estado_plan'];
   const date=/^\d{4}-\d{2}-\d{2}$/;
   if(Object.keys(b).length!==fields.length||!fields.every(k=>Object.hasOwn(b,k))||(b.id!==null&&!UUID.test(b.id||''))||(b.salida_base_id!==null&&!UUID.test(b.salida_base_id||''))||!Number.isInteger(b.revision)||b.revision<0||typeof b.experiencia_id!=='string'||!(/^[a-z0-9_-]{2,40}$/).test(b.experiencia_id)||!date.test(b.fecha_salida)||!date.test(b.fecha_regreso)||!Number.isInteger(b.precio_centavos)||b.precio_centavos<100||b.precio_centavos>100000000||!Number.isInteger(b.capacidad)||b.capacidad<1||b.capacidad>1000||!['abierta','cerrada'].includes(b.estado_plan))return fail(400,'Revisa los datos de la salida.');
   path='/rest/v1/rpc/hila_manager_guardar_salida';body=Object.fromEntries(fields.slice(1).map(k=>['p_'+k,b[k]]));
  }
  else if(b.accion==='logout'&&Object.keys(b).length===1){const r=await send('/auth/v1/logout?scope=local',{},auth);return r.ok?reply(200,{ok:true}):fail(401,'Sesión finalizada.');}
  else return fail(409,'Este módulo comercial aún no está habilitado.');
  const r=await send(path,body,auth,b.accion==='reporte'?45000:10000);
  if(!r.ok)return fail(r.status===401?401:r.status===403?403:502,'No se pudo consultar HILA Manager.');
  const d=await r.json();if(d?.ok!==true)return fail(409,typeof d?.error==='string'?d.error:'Operación no disponible.');if(d.ambiente!=='produccion')return fail(502,'Respuesta de producción inválida.');
  return reply(200,d);
 }catch{return fail(502,'No se pudo conectar con HILA Manager.');}
}
