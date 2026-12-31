// HILA producción: catálogo de solo lectura.
const QA_PROJECT='https://unzkrabfiwbwovsjsbyj.supabase.co';
function config(env){
 const SITE=env.HILA_PROD_SITE_ORIGIN||'', SB=env.HILA_PROD_SUPABASE_URL||'';
 if(!/^https:\/\/[a-z0-9.-]+$/.test(SITE)||SITE==='https://hila-3xn.pages.dev'||!/^https:\/\/[a-z0-9]{20}\.supabase\.co$/.test(SB)||SB===QA_PROJECT)return null;
 return {SITE,SB};
}
const UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const reply=(status,d)=>new Response(JSON.stringify(d),{status,headers:{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store','X-Robots-Tag':'noindex','X-Content-Type-Options':'nosniff'}});
const fail=(s,error)=>reply(s,{ok:false,error});
export async function onRequest({request,env}){
 const conf=config(env);if(!conf)return fail(503,'Configuración de producción pendiente.');const {SITE,SB}=conf;
 if(request.method!=='POST')return fail(405,'Método no permitido');
 if(new URL(request.url).origin!==SITE||request.headers.get('Origin')!==SITE)return fail(403,'Origen no autorizado');
 const key=env.HILA_PROD_SUPABASE_PUBLISHABLE_KEY||'';
 if(!/^sb_publishable_[A-Za-z0-9_-]+$/.test(key))return fail(503,'Catálogo pendiente.');
 if(!request.headers.get('content-type')?.toLowerCase().startsWith('application/json'))return fail(415,'Se requiere JSON');
 try{
  let n=0,raw='';const dec=new TextDecoder(),reader=request.body?.getReader();if(!reader)return fail(400,'Solicitud inválida');
  for(;;){const {done,value}=await reader.read();if(done)break;n+=value.byteLength;if(n>1024){await reader.cancel();return fail(400,'Solicitud inválida');}raw+=dec.decode(value,{stream:true});}
  let b;try{b=JSON.parse(raw+dec.decode());}catch{return fail(400,'Solicitud inválida');}
  let rpc,body;if(b?.accion==='catalogo'&&Object.keys(b).length===1){rpc='hila_catalogo_dinamico';body={};}
  else if(b?.accion==='cotizar'&&Object.keys(b).length===3&&Array.isArray(b.salidas)&&b.salidas.length>=1&&b.salidas.length<=4&&b.salidas.every(s=>typeof s==='string'&&UUID.test(s))&&new Set(b.salidas).size===b.salidas.length&&Number.isInteger(b.cantidad)&&b.cantidad>=1&&b.cantidad<=6){rpc='hila_cotizar_dinamico';body={p_salidas:b.salidas,p_cantidad:b.cantidad};}
  else return fail(400,'Selección inválida.');
  const r=await fetch(SB+'/rest/v1/rpc/'+rpc,{method:'POST',headers:{apikey:key,'Content-Type':'application/json'},body:JSON.stringify(body),redirect:'error',cache:'no-store',signal:AbortSignal.timeout(10000)});
  if(!r.ok)return fail(503,'Catálogo no disponible.');
  const d=await r.json();if(d?.ambiente!=='produccion')return fail(502,'Respuesta no válida.');
  if(d.ok!==true)return fail(409,typeof d.error==='string'?d.error:'Selección no disponible.');
  if(d.pago_habilitado!==false)return fail(503,'Pago todavía no habilitado.');
  return reply(200,d);
 }catch{return fail(502,'No fue posible consultar el catálogo.');}
}