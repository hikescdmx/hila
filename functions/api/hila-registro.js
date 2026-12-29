// Cloudflare Pages: isolated QA bridge. Never add production credentials here.
const SITE='https://hila-3xn.pages.dev', SB='https://unzkrabfiwbwovsjsbyj.supabase.co';
const UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const ORDER=/^ORDTST[A-Z0-9]{1,64}$/;
const money=v=>typeof v==='string'&&/^\d{1,10}\.\d{2}$/.test(v);
const reply=(status,data)=>new Response(JSON.stringify(data),{status,headers:{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store','X-Content-Type-Options':'nosniff','X-Robots-Tag':'noindex'}});
const fail=(status,error)=>reply(status,{ok:false,error});
async function same(a,b){
  if(typeof a!=='string'||typeof b!=='string'||a.length>256||b.length<32||b.length>256)return false;
  const h=async v=>new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(v)));
  const x=await h(a),y=await h(b);let d=0;for(let i=0;i<x.length;i++)d|=x[i]^y[i];return d===0;
}
function anon(k){
  try{const p=k.split('.');if(p.length!==3)return false;const v=JSON.parse(atob(p[1].replace(/-/g,'+').replace(/_/g,'/')));return v.role==='anon'&&(!v.ref||v.ref==='unzkrabfiwbwovsjsbyj');}catch{return false;}
}
async function read(req){
  const reader=req.body?.getReader();if(!reader)throw Error();let n=0,s='';const dec=new TextDecoder();
  for(;;){const {done,value}=await reader.read();if(done)break;n+=value.byteLength;if(n>1024){await reader.cancel();throw Error();}s+=dec.decode(value,{stream:true});}
  return JSON.parse(s+dec.decode());
}
function perfilQA(p){
 const keys=['perfil','seguro','experiencia','condicion','altura','peso','sangre','padecimientos','alergias','mayor','privacidad','salud','emergencia','ack','marketing','fotos'];
 return !!p&&typeof p==='object'&&!Array.isArray(p)&&Object.keys(p).length===keys.length&&keys.every(k=>Object.prototype.hasOwnProperty.call(p,k))&&
 ['aventurero_qa','explorador_qa'].includes(p.perfil)&&typeof p.seguro==='boolean'&&
 ['primera_vez','alguna_vez','seguido'].includes(p.experiencia)&&['basica','regular','buena','muy_buena'].includes(p.condicion)&&
 [160,170,180].includes(p.altura)&&[55,65,75].includes(p.peso)&&['O+','O-','A+','A-','B+','B-','AB+','AB-','desconocido'].includes(p.sangre)&&
 ['ninguno','ejemplo_qa'].includes(p.padecimientos)&&['ninguna','ejemplo_qa'].includes(p.alergias)&&
 ['mayor','privacidad','salud','emergencia','ack'].every(k=>p[k]===true)&&typeof p.marketing==='boolean'&&typeof p.fotos==='boolean';
}
export async function onRequest({request,env}){
  if(request.method!=='POST')return fail(405,'Método no permitido');
  if(new URL(request.url).origin!==SITE||request.headers.get('Origin')!==SITE)return fail(403,'Origen no autorizado');
  if(!env.HILA_PREVIEW_KEY||env.HILA_PREVIEW_KEY.length<32||!env.HILA_QA_KEY||env.HILA_QA_KEY.length<32||!anon(env.HILA_SUPABASE_ANON_KEY||'')||env.HILA_PREVIEW_KEY===env.HILA_QA_KEY)return fail(503,'Registro QA no configurado');
  if(!request.headers.get('content-type')?.toLowerCase().startsWith('application/json'))return fail(415,'Se requiere JSON');
  let b;try{b=await read(request);}catch{return fail(400,'Solicitud inválida');}
  if(!b||typeof b!=='object'||Array.isArray(b))return fail(400,'Solicitud inválida');
  const a=b.accion,k=Object.keys(b).length,token=/^[a-f0-9]{64}$/;
  const operator=(a==='participantes'&&k===2||a==='emitir'&&k===3&&Number.isInteger(b.numero)&&b.numero>=1&&b.numero<=6)&&UUID.test(b.intento_id||'');
  const individual=(['validar','completar'].includes(a)&&k===2||a==='completar_perfil'&&k===3&&perfilQA(b.perfil))&&typeof b.token==='string'&&token.test(b.token);
  if(!operator&&!individual)return fail(400,'Solicitud inválida');
  if(operator&&!await same(request.headers.get('x-hila-preview-key')||'',env.HILA_PREVIEW_KEY))return fail(403,'Clave de acceso de prueba incorrecta');
  try{
    const res=await fetch(SB+'/functions/v1/hila-registro-web-qa',{method:'POST',redirect:'error',headers:{'Content-Type':'application/json','apikey':env.HILA_SUPABASE_ANON_KEY,'Authorization':'Bearer '+env.HILA_SUPABASE_ANON_KEY,'x-hila-qa-key':env.HILA_QA_KEY},body:JSON.stringify(b),signal:AbortSignal.timeout(45000)});
    if(!res.ok)return fail(res.status===403?403:res.status===409?409:502,'No se pudo completar el registro de prueba. Consulta el estado antes de repetir.');
    const r=await res.json();if(r?.ok!==true||r.ambiente!=='prueba'||r.datos_ficticios!==true)return fail(502,'Respuesta QA no validada');
    const base={ok:true,ambiente:'prueba',datos_ficticios:true};
    if(a==='participantes'){
      const ps=r.participantes;
      if(!Array.isArray(ps)||ps.length<1||ps.length>6||ps.some((p,i)=>p.numero!==i+1||!['pendiente','completado','cancelado'].includes(p.estado)))return fail(502,'Participantes no validados');
      return reply(200,{...base,participantes:ps.map(p=>({numero:p.numero,estado:p.estado}))});
    }
    if(!Number.isInteger(r.numero)||r.numero<1||r.numero>6)return fail(502,'Participante no validado');
    if(a==='emitir'){
      if(r.numero!==b.numero||!token.test(r.token||''))return fail(502,'Acceso no validado');
      return reply(200,{...base,numero:r.numero,token:r.token});
    }
    if((a==='completar'||a==='completar_perfil')&&r.registro_completado!==true||a==='completar_perfil'&&r.perfil_qa_guardado!==true)return fail(502,'Registro no confirmado');
    return reply(200,{...base,numero:r.numero,...(['completar','completar_perfil'].includes(a)?{registro_completado:true}:{}) ,...(a==='completar_perfil'?{perfil_qa_guardado:true}:{})});
  }catch{return fail(502,'No fue posible consultar el registro QA');}
}
