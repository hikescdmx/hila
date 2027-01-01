// HILA PROD | Cancellation engine. Verify existing refund history before sending.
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

const refOK=x=>typeof x==="string"&&/^REF[A-Z0-9]{1,80}$/.test(x)&&!x.startsWith("REFTST");
const empty=noEntries;
function validate(o,q,after){
 const ps=o?.transactions?.payments,rs=o?.transactions?.refunds??[];
 if(!matches(o,{...q,total_centavos:q.precio_original_centavos})||!Array.isArray(ps)||ps.length<1||ps.length>50||new Set(ps.map(x=>x?.id)).size!==ps.length||!ps.every(x=>realPayment(x?.id))||
 !Array.isArray(rs)||new Set(rs.map(r=>r?.id)).size!==rs.length||
 ![o.refunds,o.chargebacks,o.transactions?.chargebacks,...ps.flatMap(x=>[x.refunds,x.chargebacks])].every(empty))return null;
 const p=ps.find(x=>x.id===q.pago_id);
 if(!p||cents(p.amount)!==q.precio_original_centavos||!ps.every(x=>x===p||x.status==="failed"&&zeroOrAbsent(x.paid_amount)&&zeroOrAbsent(x.confirmed_amount)))return null;
 const prev=q.previos;
 if(rs.length!==prev.length+(after?1:0)||!prev.every(x=>rs.some(r=>r.id===x.referencia&&r.transaction_id===p.id&&r.status==="processed"&&cents(r.amount)===x.importe)))return null;
 const sum=q.devuelto_previo_centavos+(after?q.importe_centavos:0);
 const fully=sum===q.precio_original_centavos;
 if(fully){if(!(o.status==="refunded"||o.status==="processed"&&o.status_detail==="refunded"))return null;}
 else if(o.status!=="processed"||!(sum>0?o.status_detail==="partially_refunded":[null,undefined,"","accredited"].includes(o.status_detail)))return null;
 if(!after){
  const paid=cents(p.paid_amount);
  const m=p.payment_method?.installments??null;
  if(p.status!=="processed"||!(sum>0?p.status_detail==="partially_refunded":p.status_detail==="accredited")||
   paid!==q.pagado_cliente_centavos||m!==q.mensualidades||(paid>q.precio_original_centavos&&!(p.payment_method?.type==="credit_card"&&Number.isInteger(m)&&m>=2&&m<=12))||
   !(cents(o.total_paid_amount)===paid||o.total_paid_amount==null&&paid===q.precio_original_centavos))return null;
  return {payment:p,multiple:ps.length>1};
 }
 const r=rs.find(x=>!prev.some(k=>k.referencia===x.id)),amt=cents(r?.amount);
 if(!refOK(r?.id)||r.status!=="processed"||r.transaction_id!==p.id||!(amt===q.importe_centavos||(q.importe_centavos===q.precio_original_centavos&&prev.length===0&&amt===q.pagado_cliente_centavos)))return null;
 return {id:r.id,amount:amt};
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
  const q=await rpc("hila_cancelacion_datos_prod",{p_id:b.id,p_reclamar:false});
  if(q.id!==b.id||!realOrder(q.orden_id)||!realPayment(q.pago_id)||!/^hila-prod-[0-9a-f-]{36}$/.test(q.referencia_externa)||
  ![q.importe_centavos,q.precio_original_centavos,q.pagado_cliente_centavos,q.devuelto_previo_centavos].every(Number.isSafeInteger)||q.importe_centavos<0||q.precio_original_centavos<=0||q.pagado_cliente_centavos<q.precio_original_centavos||q.devuelto_previo_centavos<0||q.devuelto_previo_centavos+q.importe_centavos>q.precio_original_centavos||!Array.isArray(q.previos)||!q.previos.every(x=>refOK(x.referencia)&&Number.isSafeInteger(x.importe)&&x.importe>0))return fail(409,"Caso inválido.");
  const out=(estado,extra={})=>json(200,{ok:true,ambiente:"produccion",estado,importe_centavos:q.importe_centavos,pagado_cliente_centavos:q.pagado_cliente_centavos,mensualidades:q.mensualidades,...extra});
  const notify=async()=>{
   let state=q.correo_estado;
   try{
    const rk=Deno.env.get("RESEND_PROD_API_KEY")||"";
    if(Deno.env.get("HILA_PROD_EMAILS_READY")!=="true"||!/^re_[A-Za-z0-9_-]{10,}$/.test(rk))return state;
    const mail=await rpc("hila_cancelacion_correo_prod",{p_id:b.id,p_accion:"reclamar",p_proveedor:null});
    state=mail.correo_estado;if(mail.enviar!==true)return state;
    const mx=n=>new Intl.NumberFormat("es-MX",{style:"currency",currency:"MXN"}).format(n/100);
    let id=null;
    try{
     const rr=await fetch("https://api.resend.com/emails",{method:"POST",headers:{Authorization:"Bearer "+rk,"Content-Type":"application/json","Idempotency-Key":"hila-cancel-"+b.id},body:JSON.stringify({from:"HILA · Sal a vivirlo <aventuras@hilasav.mx>",to:[mail.destinatario],subject:"HILA · Tu cancelación fue confirmada",text:"Tu cancelación ha sido procesada.\nOrden: "+mail.orden_id+"\nLugares cancelados: "+mail.lugares+"\nImporte de devolución HILA: "+mx(mail.importe_centavos)+" MXN.\n"+(mail.importe_centavos>0?"Mercado Pago confirmó la devolución por "+mx(mail.importe_mp_centavos)+" MXN. Su acreditación depende del medio de pago y del emisor.":"No corresponde devolución de dinero según la política aplicable.")+"\nSi tienes dudas, contacta a HILA.\nSal a vivirlo."}),redirect:"error",signal:AbortSignal.timeout(7000)});
     if(rr.ok){const m=await rr.json();if(typeof m.id==="string")id=m.id;}
    }catch{}
    const fin=await rpc("hila_cancelacion_correo_prod",{p_id:b.id,p_accion:"finalizar",p_proveedor:id});state=fin.correo_estado;
   }catch{}
   return state;
  };
  if(q.estado==="aplicado")return out("aplicado",{correo_estado:await notify()});
  const url=MP+"/v1/orders/"+encodeURIComponent(q.orden_id);
  const get=async()=>{const r=await fetch(url,{headers:{Authorization:"Bearer "+token},redirect:"error",signal:AbortSignal.timeout(7000)});if(r.status!==200)throw Error("MP");return r.json();};
  const apply=async(o)=>{
   const proof=q.importe_centavos===0?(validate(o,q,false)?{id:null,amount:0}:null):validate(o,q,true);
   if(!proof)return out("revision");
   await rpc("hila_cancelacion_aplicar_prod",{p_id:b.id,p_ref:proof.id,p_importe_mp:proof.amount});
   return out("aplicado",{correo_estado:await notify(),importe_mp_centavos:proof.amount});
  };
  const o=await get();
  if(q.estado==="solicitado")return await apply(o);
  if(q.estado!=="preparado")return fail(409,"Caso no disponible.");
  const pre=validate(o,q,false);
  if(!pre)return fail(409,"Mercado Pago no coincide con la compra o historial. No se envió dinero.");
  if(b.accion==="consultar")return out("preparado");
  if(Deno.env.get("HILA_PROD_REFUNDS_READY")!=="true")return fail(503,"Cancelaciones no habilitadas en la función.");
  const claim=await rpc("hila_cancelacion_datos_prod",{p_id:b.id,p_reclamar:true});
  if(claim.enviar!==true||claim.estado!=="solicitado"||claim.id!==q.id||claim.orden_id!==q.orden_id||claim.pago_id!==q.pago_id||claim.importe_centavos!==q.importe_centavos)return out("revision");
  if(q.importe_centavos===0)return await apply(o);
  const full=q.importe_centavos===q.precio_original_centavos&&q.previos.length===0;
  const body=full&&!pre.multiple?"{}":JSON.stringify({transactions:[{id:q.pago_id,...(!full?{amount:(q.importe_centavos/100).toFixed(2)}:{})}]});
  try{await fetch(url+"/refund",{method:"POST",headers:{Authorization:"Bearer "+token,"Content-Type":"application/json","X-Idempotency-Key":b.id},body,redirect:"error",signal:AbortSignal.timeout(9000)});}catch{}
  try{return await apply(await get());}catch{return out("revision");}
 }catch{return fail(502,"No se pudo verificar la cancelación. Consulta el estado antes de realizar otra devolución.");}
});
