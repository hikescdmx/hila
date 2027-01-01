// HILA PROD | Private full refund only. Never automatically retry POST.
// @ts-nocheck
const PROJECT = "https://dcuegwerwfqvyfievtcy.supabase.co";
const MP = "https://api.mercadopago.com";
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const realOrder = x => typeof x==="string" && /^ORD[A-Z0-9]{1,64}$/.test(x) && !x.startsWith("ORDTST");
const realPayment = x => typeof x==="string" && /^PAY[A-Z0-9]{1,64}$/.test(x) && !x.startsWith("PAYTST");
const json=(status,body)=>new Response(JSON.stringify(body),{status,headers:{"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store","X-Content-Type-Options":"nosniff"}});
const fail=(status,error)=>json(status,{ok:false,ambiente:"produccion",error});
const enc=new TextEncoder();
function secureEqual(a,b){
  const x=enc.encode(a||""),y=enc.encode(b||"");
  if(x.length!==y.length)return false;
  let d=0;for(let i=0;i<x.length;i++)d|=x[i]^y[i];return d===0;
}
function cents(v){
  if(typeof v!=="number"&&typeof v!=="string")return null;
  const s=String(v);
  if(!/^\d{1,10}(?:\.\d{1,2})?$/.test(s))return null;
  const [whole,dec=""]=s.split(".");
  const n=Number(whole)*100+Number(dec.padEnd(2,"0"));
  return Number.isSafeInteger(n)&&n<=2147483647?n:null;
}
const zeroOrAbsent=x=>x==null||cents(x)===0;
const noEntries=x=>x==null||Array.isArray(x)&&x.length===0;
function matches(o,s){
  return realOrder(o?.id)&&(!s.orden_id||o.id===s.orden_id)&&
    o.external_reference===s.referencia_externa&&o.currency==="MXN"&&o.country_code==="MEX"&&
    cents(o.total_amount)===s.total_centavos;
}
function terminalWithoutCharge(o){
  if(!["canceled","expired"].includes(o?.status)||!zeroOrAbsent(o.total_paid_amount))return false;
  const t=o.transactions;
  if(t!=null&&(typeof t!=="object"||Array.isArray(t)||Object.keys(t).some(k=>!["payments","refunds","chargebacks"].includes(k))))return false;
  const ps=t?.payments??[];
  return Array.isArray(ps)&&ps.length<=50&&ps.every(p=>p&&["failed","canceled","expired"].includes(p.status)&&zeroOrAbsent(p.paid_amount)&&zeroOrAbsent(p.confirmed_amount))&&
    [o.refunds,o.chargebacks,t?.refunds,t?.chargebacks,...ps.flatMap(p=>[p?.refunds,p?.chargebacks])].every(noEntries);
}
function approval(o,s){
  if(!matches(o,s)||o.status!=="processed"||
    ![null,undefined,"","accredited"].includes(o.status_detail))return null;
  const ps=o.transactions?.payments;
  if(!Array.isArray(ps)||ps.length<1||ps.length>50)return null;
  const credited=ps.filter(p=>p?.status==="processed"&&p?.status_detail==="accredited");
  if(credited.length!==1)return null;
  const p=credited[0],paid=cents(p.paid_amount),totalPaid=cents(o.total_paid_amount);
  const inst=p.payment_method?.installments??null,credit=p.payment_method?.type==="credit_card";
  if(!realPayment(p.id)||!ps.every(t=>t===p||t?.status==="failed"&&zeroOrAbsent(t.paid_amount)&&zeroOrAbsent(t.confirmed_amount))||
    ![o.refunds,o.chargebacks,o.transactions?.refunds,o.transactions?.chargebacks,...ps.flatMap(t=>[t.refunds,t.chargebacks])].every(noEntries)||
    cents(p.amount)!==s.total_centavos||paid===null||paid<s.total_centavos||
    (inst!==null&&(!Number.isInteger(inst)||inst<1||inst>120))||
    (paid>s.total_centavos&&!(credit&&Number.isInteger(inst)&&inst>=2&&inst<=12))||
    !(totalPaid===paid||o.total_paid_amount==null&&paid===s.total_centavos)||
    !(p.confirmed_amount==null||cents(p.confirmed_amount)===s.total_centavos||cents(p.confirmed_amount)===paid))return null;
  return {p_pago_id:p.id,p_importe_centavos:s.total_centavos,p_pagado_cliente_centavos:paid,p_mensualidades:inst,p_tarjeta_credito:credit};
}

const refundId=x=>typeof x==="string"&&/^REF[A-Z0-9]{1,80}$/.test(x)&&!x.startsWith("REFTST");
function confirmed(o,q){
 const p=o?.transactions?.payments,rs=o?.transactions?.refunds;
 if(!matches(o,{...q,total_centavos:q.importe_centavos})||
 !(o.status==="refunded"||o.status==="processed"&&o.status_detail==="refunded")||
 !Array.isArray(p)||p.length<1||p.length>50||new Set(p.map(x=>x?.id)).size!==p.length||
 !p.every(x=>realPayment(x?.id))||!Array.isArray(rs)||rs.length!==1||
 ![o.refunds,o.chargebacks,o.transactions?.chargebacks,...p.flatMap(x=>[x.refunds,x.chargebacks])].every(noEntries))return null;
 const paid=p.find(x=>x.id===q.pago_id),r=rs[0];
 if(!paid||cents(paid.amount)!==q.importe_centavos||!p.every(x=>x===paid||x.status==="failed"&&zeroOrAbsent(x.paid_amount)&&zeroOrAbsent(x.confirmed_amount))||
 !refundId(r?.id)||r.status!=="processed"||r.transaction_id!==q.pago_id||cents(r.amount)!==q.importe_centavos)return null;
 return r.id;
}
Deno.serve(async request=>{
 if(request.method!=="POST")return fail(405,"Método no permitido.");
 const internal=Deno.env.get("HILA_PROD_EDGE_KEY")||"",token=Deno.env.get("MP_PROD_ACCESS_TOKEN")||"";
 if(Deno.env.get("SUPABASE_URL")!==PROJECT||internal.length<40||!token.startsWith("APP_USR-"))return fail(503,"Servidor no configurado.");
 if(!secureEqual(request.headers.get("x-hila-internal-key"),internal))return fail(401,"No autorizado.");
 let key="";try{key=JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS")||"{}").default||"";}catch{}
 if(!key.startsWith("sb_secret_"))return fail(503,"Servidor no configurado.");
 try{
  const raw=await request.text();if(raw.length>1024)return fail(400,"Solicitud inválida.");
  const b=JSON.parse(raw);if(!b||Object.keys(b).length!==2||!UUID.test(b.id)||!["consultar","iniciar"].includes(b.accion))return fail(400,"Solicitud inválida.");
  const rpc=async(n,body)=>{const r=await fetch(PROJECT+"/rest/v1/rpc/"+n,{method:"POST",headers:{apikey:key,"Content-Type":"application/json"},body:JSON.stringify(body),redirect:"error",signal:AbortSignal.timeout(8000)});if(!r.ok)throw Error("RPC");const d=await r.json();if(d?.ok!==true||d.ambiente!=="produccion")throw Error("RPC");return d;};
  const q=await rpc("hila_reembolso_datos_prod",{p_id:b.id,p_reclamar:false});
  if(q.id!==b.id||!realOrder(q.orden_id)||!realPayment(q.pago_id)||!/^hila-prod-[0-9a-f-]{36}$/.test(q.referencia_externa)||!Number.isSafeInteger(q.importe_centavos)||q.importe_centavos<=0)return fail(409,"Caso inválido.");
  const out=estado=>json(200,{ok:true,ambiente:"produccion",estado,importe_centavos:q.importe_centavos});
  if(q.estado==="confirmado")return out("confirmado");
  const url=MP+"/v1/orders/"+encodeURIComponent(q.orden_id);
  const get=async()=>{const r=await fetch(url,{headers:{Authorization:"Bearer "+token},redirect:"error",signal:AbortSignal.timeout(7000)});if(r.status!==200)throw Error("MP");return r.json();};
  const apply=async(o)=>{const ref=confirmed(o,q);if(!ref)return out("revision");await rpc("hila_reembolso_aplicar_prod",{p_id:b.id,p_ref:ref,p_importe:q.importe_centavos});return out("confirmado");};
  const o=await get();
  if(q.estado==="solicitado")return await apply(o);
  if(q.estado!=="preparado")return fail(409,"Caso no disponible.");
  const a=approval(o,{...q,total_centavos:q.importe_centavos});
  if(!a||a.p_pago_id!==q.pago_id||a.p_pagado_cliente_centavos!==q.importe_centavos)return fail(409,"Mercado Pago no coincide con la compra acreditada sin financiación. No se solicitó una devolución.");
  if(b.accion==="consultar")return out("preparado");
  if(Deno.env.get("HILA_PROD_REFUNDS_READY")!=="true")return fail(503,"Reembolsos aún deshabilitados en la función.");
  const claim=await rpc("hila_reembolso_datos_prod",{p_id:b.id,p_reclamar:true});
  if(claim.enviar!==true||claim.estado!=="solicitado"||claim.id!==q.id||claim.orden_id!==q.orden_id||claim.pago_id!==q.pago_id||claim.importe_centavos!==q.importe_centavos)return out("revision");
  try{await fetch(url+"/refund",{method:"POST",headers:{Authorization:"Bearer "+token,"Content-Type":"application/json","X-Idempotency-Key":b.id},body:o.transactions.payments.length===1?"{}":JSON.stringify({transactions:[{id:q.pago_id}]}),redirect:"error",signal:AbortSignal.timeout(9000)});}catch{}
  try{return await apply(await get());}catch{return out("revision");}
 }catch{return fail(502,"No se pudo verificar el reembolso. Si se inició, consulta su estado; no hagas otra devolución por fuera.");}
});
