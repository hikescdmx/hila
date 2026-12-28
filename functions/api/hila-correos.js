// QA-only Pages bridge; no recipient or message accepted from the browser.
const SITE='https://hila-3xn.pages.dev',SB='https://unzkrabfiwbwovsjsbyj.supabase.co',UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const reply=(status,data)=>new Response(JSON.stringify(data),{status,headers:{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store','X-Robots-Tag':'noindex','X-Content-Type-Options':'nosniff'}});
const fail=(s,e)=>reply(s,{ok:false,error:e});
async function same(a,b){if(typeof a!=='string'||typeof b!=='string'||a.length>256||b.length<32)return false;const h=async v=>new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(v)));const x=await h(a),y=await h(b);let d=0;for(let i=0;i<x.length;i++)d|=x[i]^y[i];return d===0;}
function anon(k){try{const p=k.split('.');if(p.length!==3)return false;const v=JSON.parse(atob(p[1].replace(/-/g,'+').replace(/_/g,'/')));return v.role==='anon'&&(!v.ref||v.ref==='unzkrabfiwbwovsjsbyj');}catch{return false;}}
export async function onRequest({request,env}){
 if(request.method!=='POST')return fail(405,'Método no permitido');
 if(new URL(request.url).origin!==SITE||request.headers.get('Origin')!==SITE)return fail(403,'Origen no autorizado');
 if(!env.HILA_QA_KEY||env.HILA_QA_KEY.length<32||!env.HILA_PREVIEW_KEY||env.HILA_PREVIEW_KEY===env.HILA_QA_KEY||!anon(env.HILA_SUPABASE_ANON_KEY||''))return fail(503,'Configuración QA pendiente');
 if(!await same(request.headers.get('x-hila-preview-key')||'',env.HILA_PREVIEW_KEY))return fail(403,'Clave incorrecta');
 if(!request.headers.get('content-type')?.toLowerCase().startsWith('application/json'))return fail(415,'Se requiere JSON');
 try{
  const reader=request.body?.getReader();if(!reader)return fail(400,'Solicitud inválida');let size=0,raw='';const dec=new TextDecoder();for(;;){const {done,value}=await reader.read();if(done)break;size+=value.byteLength;if(size>512){await reader.cancel();return fail(400,'Solicitud inválida');}raw+=dec.decode(value,{stream:true});}
  const b=JSON.parse(raw+dec.decode());
  if(!b||typeof b!=='object'||Array.isArray(b)||Object.keys(b).length!==2||!['preparar','enviar'].includes(b.accion)||!UUID.test(b.reserva_id||''))return fail(400,'Solicitud inválida');
  const r=await fetch(SB+'/functions/v1/hila-correos-qa',{method:'POST',headers:{'Content-Type':'application/json','apikey':env.HILA_SUPABASE_ANON_KEY,'Authorization':'Bearer '+env.HILA_SUPABASE_ANON_KEY,'x-hila-qa-key':env.HILA_QA_KEY},body:JSON.stringify(b),cache:'no-store',redirect:'error',signal:AbortSignal.timeout(90000)});
  const d=await r.json();
  if(!r.ok)return fail(r.status===409?409:r.status===503?503:502,r.status===503?'Configura Resend y el destinatario autorizado en Supabase.':'No se confirmó la operación. Consulta el estado antes de repetir.');
  if(d?.ok!==true||d.ambiente!=='prueba'||['cantidad','completos','pendientes','enviados','revision'].some(k=>!Number.isInteger(d[k])||d[k]<0||d[k]>8))return fail(502,'Respuesta QA inválida');
  return reply(200,{ok:true,ambiente:'prueba',cantidad:d.cantidad,completos:d.completos,pendientes:d.pendientes,enviados:d.enviados,revision:d.revision,...(b.accion==='enviar'?{aceptados_ahora:d.aceptados_ahora,revision_ahora:d.revision_ahora,limite_qa:d.limite_qa===true}:{})});
 }catch{return fail(502,'No se pudo confirmar el resultado. Comprueba la cola antes de repetir.');}
}
