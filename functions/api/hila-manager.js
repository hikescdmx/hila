// HILA Manager: auth individual y RPC restringida. Sin service_role ni claves QA existentes.
const SITE='https://hila-3xn.pages.dev', SB='https://unzkrabfiwbwovsjsbyj.supabase.co';
const UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const reply=(status,obj)=>new Response(JSON.stringify(obj),{status,headers:{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store','X-Robots-Tag':'noindex','X-Content-Type-Options':'nosniff','Referrer-Policy':'no-referrer'}});
const fail=(s,error)=>reply(s,{ok:false,error});
export async function onRequest({request,env}){
 if(request.method!=='POST')return fail(405,'Método no permitido');
 if(new URL(request.url).origin!==SITE||request.headers.get('Origin')!==SITE)return fail(403,'Origen no autorizado');
 const key=env.HILA_SUPABASE_PUBLISHABLE_KEY||'';
 if(!/^sb_publishable_[A-Za-z0-9_-]+$/.test(key))return fail(503,'Configura HILA_SUPABASE_PUBLISHABLE_KEY en Cloudflare.');
 if(!request.headers.get('content-type')?.toLowerCase().startsWith('application/json'))return fail(415,'Se requiere JSON');
 try{
  const reader=request.body?.getReader();if(!reader)return fail(400,'Solicitud inválida');
  let size=0,raw='';const dec=new TextDecoder();for(;;){const {done,value}=await reader.read();if(done)break;size+=value.byteLength;if(size>2048){await reader.cancel();return fail(400,'Solicitud inválida');}raw+=dec.decode(value,{stream:true});}
  let b;try{b=JSON.parse(raw+dec.decode());}catch{return fail(400,'Solicitud inválida');}
  if(!b||typeof b!=='object'||Array.isArray(b))return fail(400,'Solicitud inválida');
  const base={'apikey':key,'Content-Type':'application/json'};
  const send=(path,body,headers=base)=>fetch(SB+path,{method:'POST',headers,body:JSON.stringify(body),redirect:'error',cache:'no-store',signal:AbortSignal.timeout(10000)});
  if(b.accion==='login'){
   if(Object.keys(b).length!==3||typeof b.email!=='string'||b.email.length>254||!b.email.includes('@')||typeof b.password!=='string'||b.password.length<8||b.password.length>256)return fail(400,'Completa tus credenciales.');
   const r=await send('/auth/v1/token?grant_type=password',{email:b.email,password:b.password});
   if(!r.ok)return fail(r.status===429?429:401,'No se pudo iniciar sesión.');
   const d=await r.json(),token=d.access_token;
   if(typeof token!=='string'||token.length>8192)return fail(502,'Sesión inválida');
   // No entregar token a cuentas no autorizadas.
   const auth={...base,Authorization:'Bearer '+token};
   const p=await send('/rest/v1/rpc/hila_manager_panel_qa',{},auth);
   if(!p.ok){await send('/auth/v1/logout?scope=local',{},auth).catch(()=>{});return fail(403,'Cuenta sin acceso a HILA Manager o instalación pendiente.');}
   const data=await p.json();if(data?.ok!==true||data.ambiente!=='prueba')return fail(403,'Acceso no autorizado');
   return reply(200,{...data,token});
  }
  const bearer=request.headers.get('Authorization')||'';
  if(!/^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(bearer)||bearer.length>8199)return fail(401,'Inicia sesión nuevamente.');
  const auth={...base,Authorization:bearer};
  let path,body;
  if(b.accion==='panel'&&Object.keys(b).length===1){path='/rest/v1/rpc/hila_manager_panel_qa';body={};}
  else if(['consultar','exportar'].includes(b.accion)&&Object.keys(b).length===2&&UUID.test(b.participante_id||'')){path='/rest/v1/rpc/hila_manager_ficha_qa';body={p_participante_id:b.participante_id,p_accion:b.accion};}
  else if(b.accion==='experiencias'&&Object.keys(b).length===1){path='/rest/v1/rpc/hila_manager_experiencias_qa';body={};}
  else if(b.accion==='publicaciones'&&Object.keys(b).length===1){path='/rest/v1/rpc/hila_manager_publicaciones_qa';body={};}
  else if(b.accion==='apartados'&&Object.keys(b).length===1){path='/rest/v1/rpc/hila_manager_apartados_qa';body={};}
  else if(b.accion==='apartar_qa'&&Object.keys(b).length===4&&UUID.test(b.id||'')&&Array.isArray(b.salidas)&&b.salidas.length>=1&&b.salidas.length<=4&&b.salidas.every(x=>typeof x==='string'&&UUID.test(x))&&new Set(b.salidas).size===b.salidas.length&&Number.isInteger(b.cantidad)&&b.cantidad>=1&&b.cantidad<=6){path='/rest/v1/rpc/hila_manager_apartar_qa';body={p_id:b.id,p_salidas:b.salidas,p_cantidad:b.cantidad};}
  else if(b.accion==='liberar_apartado'&&Object.keys(b).length===2&&UUID.test(b.id||'')){path='/rest/v1/rpc/hila_manager_liberar_apartado_qa';body={p_id:b.id};}
  else if(b.accion==='publicar_plan'&&Object.keys(b).length===3&&UUID.test(b.id||'')&&Number.isInteger(b.revision)&&b.revision>=1){path='/rest/v1/rpc/hila_manager_publicar_plan_qa';body={p_id:b.id,p_revision:b.revision};}

  else if(b.accion==='reembolso_aplicar'&&Object.keys(b).length===2&&UUID.test(b.id||'')){path='/rest/v1/rpc/hila_manager_aplicar_reembolso_qa';body={p_id:b.id};}
  else if(b.accion==='cancelacion_contexto'&&Object.keys(b).length===2&&UUID.test(b.reserva_id||'')){path='/rest/v1/rpc/hila_manager_cancelacion_contexto_qa';body={p_reserva_id:b.reserva_id};}
  else if(b.accion==='cancelacion_descartar'&&Object.keys(b).length===2&&UUID.test(b.id||'')){path='/rest/v1/rpc/hila_manager_descartar_cancelacion_qa';body={p_id:b.id};}
  else if(['cancelacion_cotizar','cancelacion_registrar'].includes(b.accion)){
   const save=b.accion==='cancelacion_registrar',fields=['reserva_id','salidas','numeros','motivo','solucion','fecha_aviso',...(save?['id','total_esperado_centavos','importe_previo_centavos','fecha_calculo']:[])];
   if(Object.keys(b).length!==fields.length+1||!fields.every(k=>Object.hasOwn(b,k))||!UUID.test(b.reserva_id||'')||
    !Array.isArray(b.salidas)||b.salidas.length<1||b.salidas.length>4||!b.salidas.every(x=>typeof x==='string'&&UUID.test(x))||new Set(b.salidas).size!==b.salidas.length||
    !Array.isArray(b.numeros)||b.numeros.length<1||b.numeros.length>6||!b.numeros.every(x=>Number.isInteger(x)&&x>=1&&x<=6)||new Set(b.numeros).size!==b.numeros.length||
    !['cliente','hila','clima','cambio_hila'].includes(b.motivo)||!['reembolso','saldo'].includes(b.solucion)||
    !/^\d{4}-\d{2}-\d{2}$/.test(b.fecha_aviso)||
    (save&&(!UUID.test(b.id||'')||!(b.total_esperado_centavos===null||Number.isInteger(b.total_esperado_centavos)&&b.total_esperado_centavos>=0&&b.total_esperado_centavos<=2147483647)||!Number.isInteger(b.importe_previo_centavos)||b.importe_previo_centavos<0||b.importe_previo_centavos>2147483647||!/^\d{4}-\d{2}-\d{2}$/.test(b.fecha_calculo))))return fail(400,'Revisa los datos de la solicitud.');
   path='/rest/v1/rpc/hila_manager_'+(save?'registrar':'cotizar')+'_cancelacion_auto_qa';body=Object.fromEntries(fields.map(k=>['p_'+k,b[k]]));
  }
  else if(['reembolso_iniciar','reembolso_consultar'].includes(b.accion)&&Object.keys(b).length===2&&UUID.test(b.id||'')){
   const r=await fetch(SB+'/functions/v1/hila-reembolso-qa',{method:'POST',headers:auth,body:JSON.stringify({id:b.id,accion:b.accion==='reembolso_iniciar'?'iniciar':'consultar'}),redirect:'error',cache:'no-store',signal:AbortSignal.timeout(45000)});
   let d;try{d=await r.json();}catch{d=null;}
   if(d?.ambiente!=='prueba'){
    if(r.status===401||r.status===403)return fail(409,'Supabase rechazó la autenticación de la Edge Function (HTTP '+r.status+'). Revisa su configuración JWT; no se confirma ningún reembolso.');
    if(r.status===404)return fail(409,'Edge Function hila-reembolso-qa no encontrada (HTTP 404). Revisa el despliegue.');
    return fail(502,'Edge Function sin respuesta QA válida (HTTP '+r.status+'). Consulta el estado antes de intentar otra operación.');
   }
   if(!r.ok||d.ok!==true)return fail(r.status===401?401:r.status===403?403:409,typeof d.error==='string'?d.error:'No se pudo verificar el reembolso QA.');
   return reply(200,d);
  }
  else if(b.accion==='guardar_salida'){
   const fields=['accion','id','revision','salida_base_id','experiencia_id','fecha_salida','fecha_regreso','precio_centavos','capacidad','estado_plan'];
   const date=/^\d{4}-\d{2}-\d{2}$/;
   if(Object.keys(b).length!==fields.length||!fields.every(k=>Object.hasOwn(b,k))||(b.id!==null&&!UUID.test(b.id||''))||(b.salida_base_id!==null&&!UUID.test(b.salida_base_id||''))||!Number.isInteger(b.revision)||b.revision<0||typeof b.experiencia_id!=='string'||!(/^[a-z0-9_-]{2,40}$/).test(b.experiencia_id)||!date.test(b.fecha_salida)||!date.test(b.fecha_regreso)||!Number.isInteger(b.precio_centavos)||b.precio_centavos<100||b.precio_centavos>100000000||!Number.isInteger(b.capacidad)||b.capacidad<1||b.capacidad>1000||!['abierta','cerrada'].includes(b.estado_plan))return fail(400,'Revisa los datos de la salida.');
   path='/rest/v1/rpc/hila_manager_guardar_salida_qa';body=Object.fromEntries(fields.slice(1).map(k=>['p_'+k,b[k]]));
  }
  else if(b.accion==='logout'&&Object.keys(b).length===1){await send('/auth/v1/logout?scope=local',{},auth).catch(()=>{});return reply(200,{ok:true});}
  else return fail(400,'Solicitud inválida');
  const r=await send(path,body,auth);if(!r.ok)return fail(r.status===401?401:r.status===403?403:502,'No se pudo consultar HILA Manager.');
  const d=await r.json();if(d?.ambiente!=='prueba')return fail(502,'Respuesta de prueba inválida.');if(d.ok!==true)return fail(['guardar_salida','publicar_plan','apartar_qa','liberar_apartado','cancelacion_cotizar','cancelacion_registrar','cancelacion_descartar'].includes(b.accion)?409:404,typeof d.error==='string'?d.error:'Información de prueba no disponible.');
  return reply(200,d);
 }catch{return fail(502,'No se pudo conectar con HILA Manager.');}
}
