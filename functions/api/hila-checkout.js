// HILA production checkout. Independent launch gates, no provider credentials in browser.
const SITE="https://hilasav.mx",SB="https://dcuegwerwfqvyfievtcy.supabase.co";
const UUID=/^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/i;
const reply=(status,d)=>new Response(JSON.stringify(d),{status,headers:{"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store","X-Robots-Tag":"noindex","Referrer-Policy":"no-referrer","X-Content-Type-Options":"nosniff"}});
const fail=(s,error)=>reply(s,{ok:false,error});
const email=v=>typeof v==="string"&&v.length<=254&&/^[^\s@,;<>]+@[^\s@,;<>]+\.[^\s@,;<>]+$/.test(v);
const urlOk=(s)=>{try{const u=new URL(s);return u.origin==="https://www.mercadopago.com.mx"&&!u.username&&!u.password&&u.pathname==="/checkout/v1/redirect"&&u.searchParams.getAll("order_id").length===1&&/^ORD[A-Z0-9]{1,64}$/.test(u.searchParams.get("order_id"))&&!u.searchParams.get("order_id").startsWith("ORDTST");}catch{return false;}};
export async function onRequest({request,env}){
 if(request.method!=="POST")return fail(405,"Método no permitido.");
 if(new URL(request.url).origin!==SITE||request.headers.get("Origin")!==SITE)return fail(403,"Origen no autorizado.");
 const pub=env.HILA_PROD_SUPABASE_PUBLISHABLE_KEY||"",shared=env.HILA_PROD_EDGE_KEY||"";
 if(env.HILA_PROD_SITE_ORIGIN!==SITE||env.HILA_PROD_SUPABASE_URL!==SB||!pub.startsWith("sb_publishable_")||shared.length<40)return fail(503,"Checkout no disponible.");
 if(!request.headers.get("Content-Type")?.toLowerCase().startsWith("application/json"))return fail(415,"Solicitud inválida.");
 const base={apikey:pub,"Content-Type":"application/json"};
 async function ready(){
  const sitekey=env.HILA_PROD_TURNSTILE_SITE_KEY||"",secret=env.HILA_PROD_TURNSTILE_SECRET||"";
  if(env.HILA_PROD_CHECKOUT_READY!=="true"||!sitekey||!secret)return {ventas_habilitadas:false};
  const r=await fetch(SB+"/rest/v1/rpc/hila_estado_checkout_prod",{method:"POST",headers:base,body:"{}",redirect:"error",signal:AbortSignal.timeout(8000)});
  if(!r.ok)return {ventas_habilitadas:false};const d=await r.json();
  return d?.ok===true&&d.ambiente==="produccion"&&d.ventas_habilitadas===true?{ventas_habilitadas:true,sitekey}:{ventas_habilitadas:false};
 }
 try{
  const reader=request.body?.getReader();if(!reader)return fail(400,"Solicitud inválida.");let n=0,s="";const dec=new TextDecoder();
  for(;;){const {done,value}=await reader.read();if(done)break;n+=value.byteLength;if(n>8192){await reader.cancel();return fail(413,"Solicitud demasiado grande.");}s+=dec.decode(value,{stream:true});}
  let b;try{b=JSON.parse(s+dec.decode());}catch{return fail(400,"Solicitud inválida.");}
  if(!b||typeof b!=="object"||Array.isArray(b))return fail(400,"Solicitud inválida.");
  const count=Object.keys(b).length;
  if(b.accion==="estado"&&count===1)return reply(200,{ok:true,ambiente:"produccion",...await ready()});
  if(typeof b.intento_id!=="string"||!UUID.test(b.intento_id))return fail(400,"Identificador inválido.");
  let payload;
  if(b.accion==="crear"){
   const fields=["accion","intento_id","salidas","cantidad","total_centavos","nombre","correo","acepta_requisitos","acepta_terminos","acepta_privacidad","turnstile"];
   if(count!==fields.length||!fields.every(k=>Object.hasOwn(b,k))||!Array.isArray(b.salidas)||b.salidas.length<1||b.salidas.length>4||!b.salidas.every(x=>typeof x==="string"&&UUID.test(x))||new Set(b.salidas.map(x=>x.toLowerCase())).size!==b.salidas.length||!Number.isInteger(b.cantidad)||b.cantidad<1||b.cantidad>6||!Number.isSafeInteger(b.total_centavos)||b.total_centavos<1||b.total_centavos>2147483647||typeof b.nombre!=="string"||b.nombre.trim().length<2||b.nombre.length>150||!email(b.correo)||b.acepta_requisitos!==true||b.acepta_terminos!==true||b.acepta_privacidad!==true||typeof b.turnstile!=="string"||b.turnstile.length<1||b.turnstile.length>2048)return fail(400,"Revisa los datos y las confirmaciones.");
   if(!(await ready()).ventas_habilitadas)return fail(503,"Ventas cerradas.");
   const challenge=await fetch("https://challenges.cloudflare.com/turnstile/v0/siteverify",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({secret:env.HILA_PROD_TURNSTILE_SECRET,response:b.turnstile}),redirect:"error",signal:AbortSignal.timeout(8000)});
   if(!challenge.ok)return fail(503,"No se pudo validar la verificación de seguridad.");
   const v=await challenge.json();if(v?.success!==true||v.hostname!=="hilasav.mx"||v.action!=="hila_checkout")return fail(403,"Completa nuevamente la verificación de seguridad.");
   payload={accion:"crear",intento_id:b.intento_id.toLowerCase(),salidas:b.salidas.map(x=>x.toLowerCase()),cantidad:b.cantidad,total_centavos:b.total_centavos,nombre:b.nombre.trim(),correo:b.correo.trim().toLowerCase()};
  }else if(b.accion==="verificar"&&count===2){payload={accion:"verificar",intento_id:b.intento_id.toLowerCase()};}
  else return fail(400,"Solicitud inválida.");
  const r=await fetch(SB+"/functions/v1/hila-pagos-prod",{method:"POST",headers:{...base,"x-hila-internal-key":shared},body:JSON.stringify(payload),redirect:"error",signal:AbortSignal.timeout(55000)});
  if(!r.ok)return fail(r.status===404?404:r.status===409?409:r.status===503?503:502,r.status===404?"No se localizó una orden vinculada. Conserva el mismo intento.":r.status===409?"No se pudo confirmar la operación. Conserva el mismo intento y revisa el estado.":r.status===503?"Ventas cerradas.": "No se confirmó la operación. No inicies otro pago.");
  const d=await r.json();if(d?.ok!==true||d.intento_id!==payload.intento_id)return fail(502,"Respuesta no válida; conserva el mismo intento.");
  if(b.accion==="crear"){
   if(d.estado==="created"&&d.ambiente==="produccion"&&d.total_centavos===payload.total_centavos&&urlOk(d.checkout_url))return reply(200,{ok:true,estado:"created",intento_id:d.intento_id,checkout_url:d.checkout_url});
   if(d.estado==="confirmado"||d.estado==="consultar")return reply(200,{ok:true,estado:d.estado,intento_id:d.intento_id});
  }
  if(b.accion==="verificar"&&d.ambiente==="produccion"){
   if(d.confirmada===true&&d.estado==="pagada")return reply(200,{ok:true,estado:"pagada",intento_id:d.intento_id,confirmada:true});
   if(d.confirmada===false&&["liberado","pendiente_revision"].includes(d.estado))return reply(200,{ok:true,estado:d.estado,intento_id:d.intento_id,confirmada:false});
  }
  return fail(502,"Estado no reconocido; conserva el mismo intento.");
 }catch{return fail(502,"No se confirmó la operación. No inicies otro pago.");}
}
