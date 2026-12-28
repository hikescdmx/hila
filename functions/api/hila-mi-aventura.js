// HILA V2 QA: scoped organizer capability. Never use for production.
import {onRequest as registration} from './hila-registro.js';
const SITE='https://hila-3xn.pages.dev', TTL=7*24*60*60;
const UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const CAP=/^([0-9a-f-]{36})\.(\d{10})\.([0-9a-f]{64})$/;
const enc=new TextEncoder();
const reply=(status,data)=>new Response(JSON.stringify(data),{status,headers:{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store','X-Robots-Tag':'noindex','Referrer-Policy':'no-referrer','X-Content-Type-Options':'nosniff'}});
const fail=(status,error)=>reply(status,{ok:false,error});
const bytesHex=a=>Array.from(new Uint8Array(a),b=>b.toString(16).padStart(2,'0')).join('');
const now=()=>Math.floor(Date.now()/1000);
async function signKey(env){return crypto.subtle.importKey('raw',enc.encode(env.HILA_QA_KEY),{name:'HMAC',hash:'SHA-256'},false,['sign','verify']);}
const message=(id,exp)=>enc.encode('HILA:organizer:qa:v1:'+id+':'+exp);
async function mint(id,env){const exp=now()+TTL;return id+'.'+exp+'.'+bytesHex(await crypto.subtle.sign('HMAC',await signKey(env),message(id,exp)));}
async function validate(cap,env){
 const m=typeof cap==='string'&&CAP.exec(cap);
 if(!m||!UUID.test(m[1])||Number(m[2])<=now()||Number(m[2])>now()+TTL)return null;
 const sig=new Uint8Array(m[3].match(/../g).map(x=>parseInt(x,16)));
 return await crypto.subtle.verify('HMAC',await signKey(env),sig,message(m[1],m[2]))?m[1]:null;
}
async function read(req){
 const reader=req.body?.getReader();if(!reader)throw Error();let n=0,s='';const dec=new TextDecoder();
 for(;;){const {done,value}=await reader.read();if(done)break;n+=value.byteLength;if(n>768){await reader.cancel();throw Error();}s+=dec.decode(value,{stream:true});}
 return JSON.parse(s+dec.decode());
}
// Reuse the existing deployed QA bridge; this never exposes the operator key.
async function call(env,body,key){
 const req=new Request(SITE+'/api/hila-registro',{method:'POST',headers:{Origin:SITE,'Content-Type':'application/json','x-hila-preview-key':key},body:JSON.stringify(body)});
 const r=await registration({request:req,env});return {response:r,data:await r.json()};
}
const ok=(r)=>r.response.ok&&r.data?.ok===true&&r.data.ambiente==='prueba'&&r.data.datos_ficticios===true;
export async function onRequest({request,env}){
 if(request.method!=='POST')return fail(405,'Método no permitido');
 if(new URL(request.url).origin!==SITE||request.headers.get('Origin')!==SITE)return fail(403,'Origen no autorizado');
 if(!request.headers.get('content-type')?.toLowerCase().startsWith('application/json'))return fail(415,'Se requiere JSON');
 if(!env.HILA_QA_KEY||env.HILA_QA_KEY.length<32||!env.HILA_PREVIEW_KEY||env.HILA_PREVIEW_KEY.length<32||env.HILA_QA_KEY===env.HILA_PREVIEW_KEY)return fail(503,'Configuración QA pendiente');
 try{
  const b=await read(request);if(!b||typeof b!=='object'||Array.isArray(b))return fail(400,'Solicitud inválida');
  const a=b.accion,k=Object.keys(b).length;
  if(a==='crear'&&k===2&&typeof b.intento_id==='string'&&UUID.test(b.intento_id)){
   const r=await call(env,{accion:'participantes',intento_id:b.intento_id},request.headers.get('x-hila-preview-key')||'');
   if(!ok(r))return fail(r.response.status===403?403:409,'No se pudo verificar la reserva de prueba');
   return reply(200,{ok:true,ambiente:'prueba',acceso:await mint(b.intento_id,env),cantidad:r.data.participantes.length});
  }
  if(!(a==='estado'&&k===2||a==='emitir'&&k===3&&Number.isInteger(b.numero)&&b.numero>=1&&b.numero<=6))return fail(400,'Solicitud inválida');
  const id=await validate(b.acceso,env);if(!id)return fail(403,'Acceso privado inválido o vencido');
  const r=await call(env,a==='estado'?{accion:'participantes',intento_id:id}:{accion:'emitir',intento_id:id,numero:b.numero},env.HILA_PREVIEW_KEY);
  if(!ok(r))return fail(r.response.status===403?403:r.response.status===409?409:502,'No se pudo consultar o emitir la invitación. Comprueba el estado.');
  return reply(200,a==='estado'?{ok:true,ambiente:'prueba',participantes:r.data.participantes}:{ok:true,ambiente:'prueba',numero:r.data.numero,token:r.data.token});
 }catch{return fail(400,'No se pudo procesar la solicitud de prueba');}
}
