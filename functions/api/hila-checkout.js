// HILA: saldo depende de los interruptores de lanzamiento.
// HILA production checkout. Independent launch gates, no provider credentials in browser.
const SITE="https://hilasav.mx",SB="https://dcuegwerwfqvyfievtcy.supabase.co";
const UUID=/^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/i;
const reply=(status,d)=>new Response(JSON.stringify(d),{status,headers:{"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store","X-Robots-Tag":"noindex","Referrer-Policy":"no-referrer","X-Content-Type-Options":"nosniff"}});
const fail=(s,error)=>reply(s,{ok:false,error});
const email=v=>typeof v==="string"&&v.length<=254&&/^[^\s@,;<>]+@[^\s@,;<>]+\.[^\s@,;<>]+$/.test(v);
const codeOk=v=>typeof v==="string"&&/^[a-f0-9]{64}$/.test(v);
const selection=b=>Array.isArray(b.salidas)&&b.salidas.length>=1&&b.salidas.length<=4&&b.salidas.every(x=>typeof x==="string"&&UUID.test(x))&&new Set(b.salidas.map(x=>x.toLowerCase())).size===b.salidas.length&&Number.isInteger(b.cantidad)&&b.cantidad>=1&&b.cantidad<=6;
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
  return d?.ok===true&&d.ambiente==="produccion"&&d.ventas_habilitadas===true?{ventas_habilitadas:true,sitekey,saldos_habilitados:d.saldos_habilitados===true&&env.HILA_PROD_SALDO_READY==="true"&&(typeof env.HILA_PROD_SALDO_RATE_LIMIT?.limit==="function"||env.HILA_PROD_SALDO_WAF_READY==="true")}:{ventas_habilitadas:false};
 }
 try{
  const reader=request.body?.getReader();if(!reader)return fail(400,"Solicitud inválida.");let n=0,s="";const dec=new TextDecoder();
  for(;;){const {done,value}=await reader.read();if(done)break;n+=value.byteLength;if(n>8192){await reader.cancel();return fail(413,"Solicitud demasiado grande.");}s+=dec.decode(value,{stream:true});}
  let b;try{b=JSON.parse(s+dec.decode());}catch{return fail(400,"Solicitud inválida.");}
  if(!b||typeof b!=="object"||Array.isArray(b))return fail(400,"Solicitud inválida.");
  const count=Object.keys(b).length;
  if(b.accion==="estado"&&count===1)return reply(200,{ok:true,ambiente:"produccion",...await ready()});
  async function challenge(){
   if(typeof b.turnstile!=="string"||b.turnstile.length<1||b.turnstile.length>2048)return false;
   const r=await fetch("https://challenges.cloudflare.com/turnstile/v0/siteverify",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({secret:env.HILA_PROD_TURNSTILE_SECRET,response:b.turnstile}),redirect:"error",signal:AbortSignal.timeout(8000)});
   if(!r.ok)return false;
   const v=await r.json();return v?.success===true&&v.hostname==="hilasav.mx"&&v.action==="hila_checkout";
  }
  async function rate(){
   // Pages can use a verified zone-level WAF rate limiting rule on this exact
   // POST route instead of a Worker binding. Only set WAF_READY after deploying
   // that rule on hilasav.mx; still require Turnstile and the high-entropy code.
   const ip=request.headers.get("CF-Connecting-IP");
   if(!ip)return false;
   if(typeof env.HILA_PROD_SALDO_RATE_LIMIT?.limit==="function")
    return (await env.HILA_PROD_SALDO_RATE_LIMIT.limit({key:ip})).success===true;
   return env.HILA_PROD_SALDO_WAF_READY==="true";
  }
  if(b.accion==="cotizar_saldo"){
   const fields=["accion","salidas","cantidad","correo","codigo","turnstile"];
   if(count!==fields.length||!fields.every(k=>Object.hasOwn(b,k))||!selection(b)||!email(b.correo)||!codeOk(b.codigo))return fail(400,"Saldo no disponible.");
   if(!(await ready()).saldos_habilitados)return fail(503,"Saldo no habilitado.");
   if(!await rate())return fail(429,"Espera un momento antes de consultar.");
   if(!await challenge())return fail(403,"Completa nuevamente la verificación de seguridad.");
   const r=await fetch(SB+"/functions/v1/hila-pagos-prod",{method:"POST",headers:{...base,"x-hila-internal-key":shared},body:JSON.stringify({accion:b.accion,salidas:b.salidas,cantidad:b.cantidad,correo:b.correo.trim().toLowerCase(),codigo:b.codigo}),redirect:"error",signal:AbortSignal.timeout(15000)});
   if(!r.ok)return fail(r.status===409?409:502,"No se pudo verificar el saldo.");
   const d=await r.json();
   if(d?.ok!==true||d.ambiente!=="produccion"||d.moneda!=="MXN"||!Number.isInteger(d.total_centavos)||d.total_centavos<=0||
    !Number.isInteger(d.saldo_disponible_centavos)||!Number.isInteger(d.saldo_aplicado_centavos)||d.saldo_aplicado_centavos<=0||
    !Number.isInteger(d.importe_mp_centavos)||d.importe_mp_centavos<0||d.total_centavos!==d.importe_mp_centavos+d.saldo_aplicado_centavos||
    !Number.isInteger(d.saldo_restante_centavos)||d.saldo_restante_centavos<0||d.saldo_disponible_centavos!==d.saldo_aplicado_centavos+d.saldo_restante_centavos||
    typeof d.saldo_expira_en!=="string"||!Number.isFinite(Date.parse(d.saldo_expira_en)))return fail(502,"Saldo no verificado.");
   // Allow-list: do not forward raw internal objects, code or PII.
   return reply(200,{ok:true,ambiente:"produccion",moneda:"MXN",total_centavos:d.total_centavos,saldo_disponible_centavos:d.saldo_disponible_centavos,
    saldo_aplicado_centavos:d.saldo_aplicado_centavos,importe_mp_centavos:d.importe_mp_centavos,saldo_restante_centavos:d.saldo_restante_centavos,saldo_expira_en:d.saldo_expira_en});
  }
  if(typeof b.intento_id!=="string"||!UUID.test(b.intento_id))return fail(400,"Identificador inválido.");
  let payload;
  if(b.accion==="crear"){
   const usarSaldo=Object.hasOwn(b,"codigo")||Object.hasOwn(b,"saldo_centavos");
   const fields=["accion","intento_id","salidas","cantidad","total_centavos","nombre","correo","acepta_requisitos","acepta_terminos","acepta_privacidad","turnstile",...(usarSaldo?["codigo","saldo_centavos"]:[])];
   if(count!==fields.length||!fields.every(k=>Object.hasOwn(b,k))||!Array.isArray(b.salidas)||b.salidas.length<1||b.salidas.length>4||!b.salidas.every(x=>typeof x==="string"&&UUID.test(x))||new Set(b.salidas.map(x=>x.toLowerCase())).size!==b.salidas.length||!Number.isInteger(b.cantidad)||b.cantidad<1||b.cantidad>6||!Number.isSafeInteger(b.total_centavos)||b.total_centavos<1||b.total_centavos>2147483647||typeof b.nombre!=="string"||b.nombre.trim().length<2||b.nombre.length>150||!email(b.correo)||b.acepta_requisitos!==true||b.acepta_terminos!==true||b.acepta_privacidad!==true||typeof b.turnstile!=="string"||b.turnstile.length<1||b.turnstile.length>2048)return fail(400,"Revisa los datos y las confirmaciones.");
   const cfg=await ready();
   if(!cfg.ventas_habilitadas)return fail(503,"Ventas cerradas.");
   if(usarSaldo&&(!cfg.saldos_habilitados||!codeOk(b.codigo)||!Number.isInteger(b.saldo_centavos)||b.saldo_centavos<=0||b.saldo_centavos>b.total_centavos))return fail(409,"Saldo no disponible.");
   if(usarSaldo&&!await rate())return fail(429,"Espera un momento antes de consultar.");
   if(!await challenge())return fail(403,"Completa nuevamente la verificación de seguridad.");
   payload={accion:"crear",intento_id:b.intento_id.toLowerCase(),salidas:b.salidas.map(x=>x.toLowerCase()),cantidad:b.cantidad,total_centavos:b.total_centavos,nombre:b.nombre.trim(),correo:b.correo.trim().toLowerCase(),...(usarSaldo?{codigo:b.codigo,saldo_centavos:b.saldo_centavos}:{})};
  }else if(b.accion==="verificar"&&count===2){payload={accion:"verificar",intento_id:b.intento_id.toLowerCase()};}
  else return fail(400,"Solicitud inválida.");
  const r=await fetch(SB+"/functions/v1/hila-pagos-prod",{method:"POST",headers:{...base,"x-hila-internal-key":shared},body:JSON.stringify(payload),redirect:"error",signal:AbortSignal.timeout(55000)});
  if(!r.ok)return fail(r.status===404?404:r.status===409?409:r.status===503?503:502,r.status===404?"No se localizó una orden vinculada. Conserva el mismo intento.":r.status===409?"No se pudo confirmar la operación. Conserva el mismo intento y revisa el estado.":r.status===503?"Ventas cerradas.": "No se confirmó la operación. No inicies otro pago.");
  const d=await r.json();if(d?.ok!==true||d.intento_id!==payload.intento_id)return fail(502,"Respuesta no válida; conserva el mismo intento.");
  if(b.accion==="crear"){
   if(d.estado==="created"&&d.ambiente==="produccion"&&d.total_centavos===payload.total_centavos&&(d.importe_mp_centavos===payload.total_centavos-(payload.saldo_centavos||0)||(!payload.saldo_centavos&&d.importe_mp_centavos===undefined))&&urlOk(d.checkout_url))return reply(200,{ok:true,estado:"created",intento_id:d.intento_id,checkout_url:d.checkout_url});
   if(d.estado==="confirmado"||d.estado==="consultar")return reply(200,{ok:true,estado:d.estado,intento_id:d.intento_id});
  }
  if(b.accion==="verificar"&&d.ambiente==="produccion"){
   if(d.confirmada===true&&d.estado==="pagada")return reply(200,{ok:true,estado:"pagada",intento_id:d.intento_id,confirmada:true,fuente:["saldo","mixto","mercado_pago"].includes(d.fuente)?d.fuente:"mercado_pago"});
   if(d.confirmada===false&&["liberado","pendiente_revision"].includes(d.estado))return reply(200,{ok:true,estado:d.estado,intento_id:d.intento_id,confirmada:false});
  }
  return fail(502,"Estado no reconocido; conserva el mismo intento.");
 }catch{return fail(502,"No se confirmó la operación. No inicies otro pago.");}
}

