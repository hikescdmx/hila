// HILA production registration: browser-to-private-edge proxy.
const SITE="https://hilasav.mx", SB="https://dcuegwerwfqvyfievtcy.supabase.co";
const ACTIONS=["organizador","invitacion"];
const reply=(status,data)=>new Response(JSON.stringify(data),{status,headers:{"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store","Referrer-Policy":"no-referrer","X-Robots-Tag":"noindex","X-Content-Type-Options":"nosniff"}});
const fail=(s,error)=>reply(s,{ok:false,error});
export async function onRequest({request,env}){
 if(request.method!=="POST")return fail(405,"Método no permitido.");
 if(new URL(request.url).origin!==SITE||request.headers.get("Origin")!==SITE)return fail(403,"Origen no autorizado.");
 const key=env.HILA_PROD_SUPABASE_PUBLISHABLE_KEY||"", shared=env.HILA_PROD_EDGE_KEY||"";
 if(env.HILA_PROD_SITE_ORIGIN!==SITE||env.HILA_PROD_SUPABASE_URL!==SB||!key.startsWith("sb_publishable_")||shared.length<40)return fail(503,"Registro no disponible temporalmente.");
 if(!request.headers.get("Content-Type")?.toLowerCase().startsWith("application/json"))return fail(415,"Solicitud inválida.");
 try{
  const reader=request.body?.getReader();if(!reader)return fail(400,"Solicitud inválida.");
  let n=0,s="";const d=new TextDecoder();for(;;){const {done,value}=await reader.read();if(done)break;n+=value.byteLength;if(n>12000){await reader.cancel();return fail(413,"Solicitud demasiado grande.");}s+=d.decode(value,{stream:true});}
  let b;try{b=JSON.parse(s+d.decode());}catch{return fail(400,"Solicitud inválida.");}
  if(!b||typeof b!=="object"||Array.isArray(b)||!ACTIONS.includes(b.accion)||typeof b.token!=="string"||!/^[a-f0-9]{64}$/.test(b.token))return fail(400,"Acceso inválido.");
  const r=await fetch(SB+"/functions/v1/hila-registro-prod",{method:"POST",headers:{apikey:key,"x-hila-internal-key":shared,"Content-Type":"application/json"},body:JSON.stringify(b),redirect:"error",signal:AbortSignal.timeout(15000)});
  if(!r.ok)return fail(r.status===403?403:r.status===400?400:503,r.status===403?"Acceso no disponible, vencido o con datos inválidos.":r.status===400?"Solicitud inválida.":"Registro no disponible temporalmente.");
  const data=await r.json();return data?.ok===true?reply(200,data):fail(503,"Registro no disponible temporalmente.");
 }catch{return fail(503,"Registro no disponible temporalmente.");}
}
