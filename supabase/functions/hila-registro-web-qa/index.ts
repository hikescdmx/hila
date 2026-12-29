// HILA-dev only: registration access and synthetic participant records.
function perfilQA(p){
 const keys=['perfil','seguro','experiencia','condicion','altura','peso','sangre','padecimientos','alergias','mayor','privacidad','salud','emergencia','ack','marketing','fotos'];
 return !!p&&typeof p==='object'&&!Array.isArray(p)&&Object.keys(p).length===keys.length&&keys.every(k=>Object.prototype.hasOwnProperty.call(p,k))&&
 ['aventurero_qa','explorador_qa'].includes(p.perfil)&&typeof p.seguro==='boolean'&&
 ['primera_vez','alguna_vez','seguido'].includes(p.experiencia)&&['basica','regular','buena','muy_buena'].includes(p.condicion)&&
 [160,170,180].includes(p.altura)&&[55,65,75].includes(p.peso)&&['O+','O-','A+','A-','B+','B-','AB+','AB-','desconocido'].includes(p.sangre)&&
 ['ninguno','ejemplo_qa'].includes(p.padecimientos)&&['ninguna','ejemplo_qa'].includes(p.alergias)&&
 ['mayor','privacidad','salud','emergencia','ack'].every(k=>p[k]===true)&&typeof p.marketing==='boolean'&&typeof p.fotos==='boolean';
}
Deno.serve(async req=>{
  const project='https://unzkrabfiwbwovsjsbyj.supabase.co', uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/, tokenPattern=/^[a-f0-9]{64}$/;
  const json=(status,data)=>new Response(JSON.stringify(data),{status,headers:{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store'}});
  const fail=(status,error)=>json(status,{ok:false,error});
  if(req.method!=='POST')return fail(405,'Método no permitido');
  const secret=Deno.env.get('HILA_QA_KEY'),supplied=req.headers.get('x-hila-qa-key')||'';
  if(Deno.env.get('SUPABASE_URL')!==project||!secret||secret.length<32)return fail(503,'Configuración QA pendiente');
  if(supplied.length>256)return fail(403,'Acceso denegado');
  const hash=async s=>new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(s)));
  const a=await hash(secret),b=await hash(supplied);let diff=0;for(let i=0;i<a.length;i++)diff|=a[i]^b[i];if(diff)return fail(403,'Acceso denegado');
  let input;
  try{
    if(!req.headers.get('content-type')?.toLowerCase().startsWith('application/json'))return fail(415,'Se requiere JSON');
    const reader=req.body?.getReader();if(!reader)return fail(400,'Solicitud inválida');
    let size=0,raw='';const dec=new TextDecoder();
    for(;;){const {done,value}=await reader.read();if(done)break;size+=value.byteLength;if(size>1024){await reader.cancel();return fail(413,'Solicitud demasiado grande');}raw+=dec.decode(value,{stream:true});}
    input=JSON.parse(raw+dec.decode());if(!input||typeof input!=='object'||Array.isArray(input))return fail(400,'Solicitud inválida');
  }catch{return fail(400,'Solicitud inválida');}
  const action=input.accion, keys=Object.keys(input).length;
  const operator=(action==='participantes'&&keys===2||action==='emitir'&&keys===3&&Number.isInteger(input.numero)&&input.numero>=1&&input.numero<=6)&&typeof input.intento_id==='string'&&uuid.test(input.intento_id);
  const individual=(action==='validar'&&keys===2||action==='completar'&&keys===2||action==='completar_perfil'&&keys===3&&perfilQA(input.perfil))&&typeof input.token==='string'&&tokenPattern.test(input.token);
  if(!operator&&!individual)return fail(400,'Solicitud inválida; no se aceptan datos personales');
  try{
    const dbKey=JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS')||'{}').default||Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
    if(!dbKey)return fail(503,'Configuración pendiente');
    const headers={'apikey':dbKey,...(dbKey.startsWith('sb_secret_')?{}:{Authorization:'Bearer '+dbKey}),'Content-Type':'application/json'};
    const rpc=async(name,body)=>{
      const r=await fetch(project+'/rest/v1/rpc/'+name,{method:'POST',headers,body:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(8000)});
      if(r.status!==200)throw Error('RPC QA');return r.json();
    };
    const query=async(table,params)=>{
      const u=new URL(project+'/rest/v1/'+table);for(const [k,v] of Object.entries(params))u.searchParams.set(k,String(v));
      const r=await fetch(u,{headers,redirect:'error',signal:AbortSignal.timeout(8000)});if(r.status!==200)throw Error('Query QA');return r.json();
    };
    async function participants(id){
      const snap=await rpc('hila_consultar_checkout_prueba',{p_intento_id:id});
      const count=snap?.cotizacion?.cantidad;
      if(snap?.ok!==true||snap.intento_id!==id||snap.confirmado!==true||!/^ORDTST[A-Z0-9]{1,64}$/.test(snap.orden_id||'')||snap.cotizacion?.reservable!==false||snap.cotizacion?.moneda!=='MXN'||!Number.isInteger(count)||count<1||count>6)return null;
      const rs=await query('reservas',{select:'id,es_prueba,estado,cantidad,total_centavos',id:'eq.'+id,limit:2});
      const r=Array.isArray(rs)&&rs.length===1?rs[0]:null;
      if(r?.id!==id||r.es_prueba!==true||r.estado!=='pagada'||r.cantidad!==count||r.total_centavos!==snap.cotizacion.total_centavos)return null;
      const ps=await query('participantes',{select:'id,reserva_id,numero,estado,cancelado_qa',reserva_id:'eq.'+id,order:'numero.asc',limit:7});
      if(!Array.isArray(ps)||ps.length!==count||ps.some((p,i)=>!uuid.test(p.id||'')||p.reserva_id!==id||p.numero!==i+1||!['pendiente','completado'].includes(p.estado)||typeof p.cancelado_qa!=='boolean'))return null;
      return ps.map(p=>({...p,estado:p.cancelado_qa?'cancelado':p.estado}));
    }
    if(operator){
      const ps=await participants(input.intento_id);if(!ps)return fail(409,'Reserva de prueba no elegible');
      if(action==='participantes')return json(200,{ok:true,ambiente:'prueba',participantes:ps.map(p=>({numero:p.numero,estado:p.estado})),datos_ficticios:true});
      const p=ps.find(x=>x.numero===input.numero);if(!p||p.estado!=='pendiente')return fail(409,'Participante no disponible');
      const issued=await rpc('hila_emitir_acceso_prueba',{p_participante_id:p.id});
      if(issued?.ok!==true||!tokenPattern.test(issued.token||''))return fail(409,'No se emitió el acceso');
      return json(200,{ok:true,ambiente:'prueba',numero:p.numero,token:issued.token,datos_ficticios:true});
    }
    const args={p_token:input.token}, valid=await rpc('hila_validar_acceso_prueba',args);
    if(valid?.valido!==true||!uuid.test(valid.participante_id||'')||!Number.isInteger(valid.numero))return fail(403,'Acceso inválido, vencido o utilizado');
    const matches=await query('participantes',{select:'id,reserva_id,numero,estado',id:'eq.'+valid.participante_id,limit:2});
    const p=Array.isArray(matches)&&matches.length===1?matches[0]:null;
    if(p?.id!==valid.participante_id||p.numero!==valid.numero||!uuid.test(p.reserva_id||''))return fail(403,'Acceso inválido');
    const ps=await participants(p.reserva_id);
    if(!ps?.some(x=>x.id===p.id&&x.estado==='pendiente'))return fail(403,'Acceso inválido');
    if(action==='validar')return json(200,{ok:true,ambiente:'prueba',numero:p.numero,datos_ficticios:true});
    const variable=action==='completar_perfil';
    const completed=await rpc(variable?'hila_completar_perfil_prueba':'hila_completar_participante_prueba',variable?{...args,p_perfil:input.perfil}:args);
    if(completed?.ok!==true||completed.ambiente!=='prueba'||completed.numero!==p.numero||completed.token_consumido!==true||completed.estado!=='completado'||(variable&&completed.perfil_qa_guardado!==true))return fail(403,'Acceso inválido, vencido o utilizado');
    return json(200,{ok:true,ambiente:'prueba',numero:p.numero,datos_ficticios:true,registro_completado:true,...(variable?{perfil_qa_guardado:true}:{})});
  }catch{return fail(502,'No se pudo confirmar la operación de registro QA');}
});
