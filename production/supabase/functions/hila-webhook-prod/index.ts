// HILA: compatible con 019; saldo permanece cerrado hasta activación.
// HILA PROD | Mercado Pago signed Orders webhook. No order creation or refund.
// @ts-nocheck
const PROJECT="https://dcuegwerwfqvyfievtcy.supabase.co";
const MP="https://api.mercadopago.com";
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const realOrder = x => typeof x==="string" && /^ORD[A-Z0-9]{1,64}$/.test(x) && !x.startsWith("ORDTST");
const realPayment = x => typeof x==="string" && /^PAY[A-Z0-9]{1,64}$/.test(x) && !x.startsWith("PAYTST");
const json=(status,body)=>new Response(JSON.stringify(body),{status,headers:{"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store","X-Content-Type-Options":"nosniff"}});
const fail=(status,error)=>json(status,{ok:false,ambiente:"produccion",error});
const enc=new TextEncoder();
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
    cents(o.total_amount)===s.importe_mp_centavos;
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
    cents(p.amount)!==s.importe_mp_centavos||paid===null||paid<s.importe_mp_centavos||
    (inst!==null&&(!Number.isInteger(inst)||inst<1||inst>120))||
    (paid>s.importe_mp_centavos&&!(credit&&Number.isInteger(inst)&&inst>=2&&inst<=24))||
    !(totalPaid===paid||o.total_paid_amount==null&&paid===s.importe_mp_centavos)||
    !(p.confirmed_amount==null||cents(p.confirmed_amount)===s.importe_mp_centavos||cents(p.confirmed_amount)===paid))return null;
  return {p_pago_id:p.id,p_importe_centavos:s.importe_mp_centavos,p_pagado_cliente_centavos:paid,p_mensualidades:inst,p_tarjeta_credito:credit};
}

async function validSignature(request,secret){
  const params=new URL(request.url).searchParams;
  const ids=params.getAll("data.id"),types=params.getAll("type");
  const id=ids[0]||"",requestId=request.headers.get("x-request-id")||"";
  const signature=request.headers.get("x-signature")||"";
  if(ids.length!==1||types.length!==1||!/^[A-Za-z0-9]{1,80}$/.test(id)||
    !/^[A-Za-z0-9_-]{1,128}$/.test(requestId)||signature.length>512)return null;
  const parts=signature.split(",").map(x=>x.trim());
  const times=parts.filter(x=>x.startsWith("ts=")),macs=parts.filter(x=>x.startsWith("v1="));
  const ts=times[0]?.slice(3)||"",v1=macs[0]?.slice(3)||"";
  if(times.length!==1||macs.length!==1||!/^\d{10}(?:\d{3})?$/.test(ts)||!/^[a-f0-9]{64}$/i.test(v1))return null;
  const time=Number(ts)*(ts.length===10?1000:1);
  if(Math.abs(Date.now()-time)>300000)return null;
  const key=await crypto.subtle.importKey("raw",enc.encode(secret),{name:"HMAC",hash:"SHA-256"},false,["verify"]);
  const mac=Uint8Array.from(v1.match(/../g),x=>parseInt(x,16));
  for(const form of new Set([id,id.toLowerCase()])){
    if(await crypto.subtle.verify("HMAC",key,mac,enc.encode("id:"+form+";request-id:"+requestId+";ts:"+ts+";")))return {id:id.toUpperCase(),type:types[0]};
  }
  return null;
}
Deno.serve(async request=>{
  if(request.method!=="POST")return fail(405,"Método no permitido.");
  const project=Deno.env.get("SUPABASE_URL"),secret=Deno.env.get("MP_PROD_WEBHOOK_SECRET")||"",token=Deno.env.get("MP_PROD_ACCESS_TOKEN")||"";
  if(project!==PROJECT||secret.length<16||!token.startsWith("APP_USR-")||token.length<30)return fail(503,"Configuración pendiente.");
  try{
    const event=await validSignature(request,secret);
    if(!event)return fail(401,"Firma inválida.");
    const report=(data)=>{
      const out={ok:true,ambiente:"produccion",firma_verificada:true,...data};
      console.info(JSON.stringify({evento:"hila_webhook_prod",...out}));
      return json(200,out);
    };
    // Signed sandbox/simulator IDs are ACKed, but never queried or persisted.
    // The body supplied by the provider is not used to authorize any mutation.
    if(event.type!=="order"||!realOrder(event.id))return report({ignorada:true,confirmada:false});
    let dbKey="";
    try{dbKey=JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS")||"{}").default||"";}catch{}
    if(!dbKey.startsWith("sb_secret_"))return fail(503,"Secret key moderna pendiente.");
    const rpc=async(name,body)=>{
      const r=await fetch(PROJECT+"/rest/v1/rpc/"+name,{method:"POST",redirect:"error",
        headers:{apikey:dbKey,"Content-Type":"application/json"},body:JSON.stringify(body),signal:AbortSignal.timeout(4500)});
      if(!r.ok)throw Error("RPC "+r.status);
      return r.json();
    };
    const r=await fetch(MP+"/v1/orders/"+encodeURIComponent(event.id),{
      method:"GET",redirect:"error",headers:{Authorization:"Bearer "+token},signal:AbortSignal.timeout(6000)});
    // A signed simulator may use a dummy production-shaped ID, nonexistent
    // in this account. Do not acknowledge it as a verified real order.
    if(!r.ok)return fail(502,"No se pudo consultar la orden.");
    const o=await r.json();
    if(o?.id!==event.id)return fail(409,"Orden no coincide con la notificación.");
    const match=typeof o.external_reference==="string"&&/^hila-prod-([0-9a-f-]{36})$/.exec(o.external_reference);
    if(!match||!UUID.test(match[1]))return report({ignorada:true,confirmada:false});
    const id=match[1];
    let s=await rpc("hila_consultar_intento_prod",{p_intento_id:id,p_orden_id:null});
    if(s?.ok!==true||s.ambiente!=="produccion"||s.intento_id!==id||s.moneda!=="MXN"||
      !Number.isInteger(s.importe_mp_centavos)||s.importe_mp_centavos<=0||
      !Number.isInteger(s.total_centavos)||!Number.isInteger(s.saldo_aplicado_centavos)||s.saldo_aplicado_centavos<0||
      s.importe_mp_centavos+s.saldo_aplicado_centavos!==s.total_centavos||s.referencia_externa!==o.external_reference||!matches(o,s))return fail(409,"Intención local no coincide; revisar.");
    if(terminalWithoutCharge(o)){
      if(!s.orden_id){
        const bind=await rpc(s.saldo_aplicado_centavos>0?"hila_saldo_asociar_orden_prod":"hila_asociar_orden_prod",{p_intento_id:id,p_orden_id:o.id,p_referencia:s.referencia_externa,p_monto_centavos:s.importe_mp_centavos});
        if(bind?.ok!==true)return fail(409,"No se pudo vincular orden terminal.");
      }
      const released=await rpc(s.saldo_aplicado_centavos>0?"hila_saldo_liberar_checkout_prod":"hila_liberar_checkout_prod",{p_intento_id:id,p_orden_id:o.id,p_referencia:s.referencia_externa,p_monto_centavos:s.importe_mp_centavos,p_estado_terminal:o.status});
      if(released?.ok!==true)return fail(409,"Orden terminal requiere revisión; no liberar.");
      return report({ignorada:false,confirmada:false,liberada:true,reintento:released.reintento===true});
    }
    // Uncertain, refunded or disputed orders never release seats here.
    if(o.status!=="processed")return report({ignorada:false,confirmada:false,requiere_revision:!["created","action_required","processing"].includes(o.status)});
    const a=approval(o,s);
    if(!a)return fail(409,"Pago no conciliable automáticamente; conservar cupos y revisar.");
    if(!s.orden_id){
      const bind=await rpc(s.saldo_aplicado_centavos>0?"hila_saldo_asociar_orden_prod":"hila_asociar_orden_prod",{p_intento_id:id,p_orden_id:o.id,p_referencia:s.referencia_externa,p_monto_centavos:s.importe_mp_centavos});
      if(bind?.ok!==true)return fail(409,"No se pudo vincular la orden.");
      s={...s,orden_id:o.id};
    }
    const done=await rpc(s.saldo_aplicado_centavos>0?"hila_saldo_confirmar_pago_prod":"hila_confirmar_pago_prod",{p_intento_id:id,p_orden_id:o.id,p_referencia:s.referencia_externa,...a});
    if(done?.ok!==true)return fail(409,"Conciliación pendiente de revisión.");
    return report({ignorada:false,confirmada:done.estado_reserva==="pagada",reintento:done.reintento===true});
  }catch{
    return fail(502,"No se pudo verificar la notificación. Reintentar.");
  }
});

