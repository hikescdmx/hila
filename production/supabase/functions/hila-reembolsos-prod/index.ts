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
const hex=bytes=>Array.from(new Uint8Array(bytes),x=>x.toString(16).padStart(2,"0")).join("");
async function saldoCode(secret,id){
 const key=await crypto.subtle.importKey("raw",enc.encode(secret),{name:"HMAC",hash:"SHA-256"},false,["sign"]);
 return hex(await crypto.subtle.sign("HMAC",key,enc.encode("HILA-SALDO-CODIGO-V1:"+id)));
}
async function hashCode(code){return hex(await crypto.subtle.digest("SHA-256",enc.encode(code)));}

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
  if(fully&&q.importe_centavos===0){
   if(p.status!=="refunded"&&!(p.status==="processed"&&p.status_detail==="refunded"))return null;
   return {payment:p,multiple:ps.length>1};
  }
  const paid=cents(p.paid_amount);
  const m=p.payment_method?.installments??null;
  if(p.status!=="processed"||!(sum>0?p.status_detail==="partially_refunded":p.status_detail==="accredited")||
   paid!==q.pagado_cliente_centavos||m!==q.mensualidades||(paid>q.precio_original_centavos&&!(p.payment_method?.type==="credit_card"&&Number.isInteger(m)&&m>=2&&m<=24))||
   !(cents(o.total_paid_amount)===paid||o.total_paid_amount==null&&paid===q.precio_original_centavos))return null;
  return {payment:p,multiple:ps.length>1};
 }
 const r=rs.find(x=>!prev.some(k=>k.referencia===x.id)),amt=cents(r?.amount);
 if(!refOK(r?.id)||r.status!=="processed"||r.transaction_id!==p.id||!(amt===q.importe_centavos||(q.importe_centavos===q.precio_original_centavos&&prev.length===0&&amt===q.pagado_cliente_centavos)))return null;
 return {id:r.id,amount:amt};
}
// Keep cancellation transactional: no access tokens, tracking links or personal data beyond the order reference.
function renderCancellation(mail){
 const esc=v=>String(v).replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;").replace(/"/g,"&quot;").replace(/'/g,"&#39;");
 const mx=n=>new Intl.NumberFormat("es-MX",{style:"currency",currency:"MXN"}).format(n/100)+" MXN";
 const paid=mail.importe_mp_centavos>0;
 const amount=paid?mx(mail.importe_mp_centavos):mx(0);
 const providerAmount=paid?mx(mail.importe_mp_centavos):null;
 const note=paid?"Mercado Pago confirmó la devolución por "+providerAmount+". La acreditación depende del medio de pago y del emisor.":"No se enviará dinero a tu medio de pago.";
 const credit=mail.saldo_nuevo_centavos||0,restored=mail.saldo_restituido_centavos||0,lapsed=mail.saldo_vencido_centavos||0;
 const date=v=>new Intl.DateTimeFormat("es-MX",{dateStyle:"long",timeZone:"America/Mexico_City"}).format(new Date(v));
 const creditLines=[...(credit?[["Nuevo saldo HILA",mx(credit)],["Vigencia",date(mail.saldo_expira_en)],["Código privado",mail.codigo]]:[]),
  ...(restored?[["Saldo devuelto a tu código anterior",mx(restored)],["Vigencia original",date(mail.saldo_vigencia_original)],...(mail.codigo_original?[["Tu código HILA original",mail.codigo_original]]:[])]:[]),
  ...(lapsed?[["Saldo original vencido",mx(lapsed)]]:[])];
 const creditNote=[
  ...(credit?["Para utilizar tu nuevo saldo HILA, guarda el código privado de este correo."]:[]),
  ...(restored?[mail.codigo_original
   ?(credit
    ?"Para el saldo recuperado, vuelve a utilizar el código HILA original que aparece arriba. Su vigencia no cambia."
    :"Recuperaste tu saldo y conservas tu código original. Puedes utilizarlo nuevamente en tu próxima aventura; su vigencia original no cambia.")
   :(credit
    ?"Para el saldo recuperado, utiliza el mismo código privado que recibiste cuando se emitió ese saldo. Su vigencia original no cambia."
    :"No necesitas un código nuevo: utiliza el mismo código privado que recibiste cuando se emitió este saldo. Su vigencia original no cambia.")]:[]),
  ...(credit||restored?["Al reservar en hilasav.mx, usa el mismo correo de tu compra original. Puedes conservar el saldo que no utilices hasta su vencimiento."]:[])
 ].join(" ");
 const subject="HILA · Tu cancelación fue confirmada";
 const text="Tu cancelación ha sido procesada.\nOrden: "+mail.orden_id+"\nLugares cancelados: "+mail.lugares+"\nDevolución al medio de pago: "+amount+".\n"+note+"\n"+creditLines.map(([l,v])=>l+": "+v).join("\n")+"\n"+creditNote+"\nSi tienes dudas, contacta a HILA.\nHILA · Sal a vivirlo.";
 const html=`<!doctype html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Tu cancelación fue confirmada</title></head>
 <body style="margin:0;padding:0;background:#EDE9E0;color:#122A35;font-family:Arial,Helvetica,sans-serif;">
 <div style="display:none!important;visibility:hidden;opacity:0;height:0;width:0;overflow:hidden;">Consulta el resumen de tu cancelación y el estado de tu devolución.</div>
 <table role="presentation" width="100%" cellspacing="0" cellpadding="0" bgcolor="#EDE9E0"><tr><td align="center" style="padding:16px 10px 28px;">
 <!--[if mso]><table role="presentation" width="560" align="center"><tr><td><![endif]-->
 <table role="presentation" width="100%" cellspacing="0" cellpadding="0" bgcolor="#F8F4EA" style="max-width:560px;margin:auto;">
 <tr><td style="padding:13px 24px;border-bottom:1px solid #E3DED2;"><table role="presentation" width="100%" cellspacing="0" cellpadding="0"><tr><td><img src="https://hilasav.mx/hila-email-logo.png" alt="HILA · Sal a vivirlo." width="84" style="display:block;width:84px;height:auto;border:0;color:#153F2C;font-weight:bold;"></td><td align="right" style="font-size:11px;letter-spacing:1px;color:#455967;">TU RESERVA</td></tr></table></td></tr>
 <tr><td bgcolor="#122A35" style="padding:34px 26px 30px;"><p style="font-size:12px;letter-spacing:2px;font-weight:bold;margin:0 0 16px;color:#E7B961;">CANCELACIÓN CONFIRMADA</p><h1 style="font-size:34px;line-height:1.1;letter-spacing:-1px;margin:0 0 14px;color:#FFF9EF;">Tu cancelación está confirmada.</h1><p style="font-size:16px;line-height:1.5;margin:0;color:#FFF9EF;">Hemos procesado la cancelación de los lugares indicados en tu reserva.</p></td></tr>
 <tr><td style="padding:26px 24px 30px;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border:1px solid #D8D5CB;border-radius:10px;">
 <tr><td bgcolor="#E9EBE4" style="padding:22px;border-radius:10px 10px 0 0;"><p style="margin:0 0 8px;font-size:12px;font-weight:bold;letter-spacing:1px;color:#455967;">DEVOLUCIÓN AL MEDIO DE PAGO</p><p style="margin:0;font-size:32px;line-height:1.2;font-weight:bold;color:#122A35;">${esc(amount)}</p></td></tr>
 <tr><td style="padding:18px 20px;"><table role="presentation" width="100%" cellspacing="0" cellpadding="0"><tr><td style="font-size:14px;color:#455967;padding-bottom:10px;">Lugares cancelados</td><td align="right" style="font-size:16px;font-weight:bold;color:#122A35;padding-bottom:10px;">${esc(mail.lugares)}</td></tr><tr><td colspan="2" style="border-top:1px solid #D8D5CB;padding-top:12px;font-size:12px;color:#455967;">REFERENCIA DE ORDEN<br><strong style="font-size:14px;color:#122A35;word-break:break-all;">${esc(mail.orden_id)}</strong></td></tr></table></td></tr></table>
 ${creditLines.length?'<table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="margin-top:20px;border:1px solid #D8D5CB;border-radius:10px;background:#E9EBE4;">'+creditLines.map(([l,v])=>'<tr><td style="padding:11px 18px;font-size:14px;color:#122A35;">'+esc(l)+'<br><strong style="word-break:break-all;font-size:16px;">'+esc(v)+'</strong></td></tr>').join("")+'</table><p style="font-size:14px;line-height:1.5;color:#455967;">'+esc(creditNote)+'</p>':''}
 <h2 style="font-size:22px;line-height:1.2;color:#122A35;margin:25px 0 10px;">${paid?"Sobre tu devolución":"Sobre tu cancelación"}</h2><p style="font-size:16px;line-height:1.6;color:#455967;margin:0 0 16px;">${esc(note)}</p>
 <p style="font-size:15px;line-height:1.5;color:#455967;margin:0;">Si tienes dudas, contacta a HILA. Esperamos volver a encontrarnos en otra aventura.</p></td></tr>
 <tr><td align="center" style="padding:22px 24px;border-top:1px solid #D8D5CB;"><p style="font-size:17px;font-weight:bold;color:#122A35;margin:0 0 8px;">HILA · Sal a vivirlo.</p><p style="font-size:11px;line-height:1.5;color:#52636A;margin:0;">Notificación de cancelación. No es un comprobante fiscal.</p></td></tr>
 </table><!--[if mso]></td></tr></table><![endif]--></td></tr></table></body></html>`;
 return {subject,text,html};
}

// Reporte de cobros: lee únicamente los campos económicos necesarios. No persiste CSV ni PII.
const REPORT="/v1/reporting/operations/activities_collection";
const requiredFeeFields=["external_reference","operation_id","status","operation_type","transaction_amount","mercadopago_fee","marketplace_fee","shipping_cost","coupon_fee","net_received_amount","installments","financing_fee","sub_unit"];
const recordUUID=/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i;
function csvRows(raw,sep){
 const rows=[];let row=[],val="",quoted=false,closed=false;
 for(let i=0;i<raw.length;i++){
  const c=raw[i];
  if(quoted){if(c==='"'){if(raw[i+1]==='"'){val+='"';i++;}else{quoted=false;closed=true;}}else val+=c;continue;}
  if(c===sep){row.push(val);val="";closed=false;}
  else if(c==="\n"||c==="\r"){if(c==="\r"&&raw[i+1]==="\n")i++;row.push(val);if(row.some(x=>x!==""))rows.push(row);row=[];val="";closed=false;}
  else if(c==='"'&&val===""&&!closed)quoted=true;
  else{if(closed||c==='"')throw Error("CSV");val+=c;}
  if(val.length>100000||row.length>250||rows.length>20000)throw Error("CSV limits");
 }
 if(quoted)throw Error("CSV unclosed");
 row.push(val);if(row.some(x=>x!==""))rows.push(row);
 return rows;
}
function parseFeeReport(raw,s){
 const key=x=>{const t=x.trim().replace(/^\uFEFF/,"");return /\(([a-z_]+)\)$/.exec(t)?.[1]||t;};
 let matches=[];
 for(const sep of [";",",","\t"]){
  try{const rows=csvRows(raw,sep);if(!rows.length)continue;const h=rows[0].map(key);
   if(requiredFeeFields.every(k=>h.filter(x=>x===k).length===1))matches.push({rows,h});
  }catch{}
 }
 if(matches.length!==1)return null;
 const {rows,h}=matches[0],col=k=>h.indexOf(k);
 const candidates=rows.slice(1).filter(r=>r[col("external_reference")]===s.referencia);
 if(candidates.length!==1||candidates[0].length!==h.length)return null;
 const row=candidates[0],get=k=>row[col(k)].trim();
 const money=k=>{let v=get(k);if(!/^-?\d{1,10}(?:[.,]\d{1,2})?$/.test(v))return null;const sign=v.startsWith("-")?-1:1;v=v.replace(/^-/,"").replace(",",".");const n=cents(v);return n==null?null:sign*n;};
 const amount=money("transaction_amount"),fee=money("mercadopago_fee"),net=money("net_received_amount");
 if(get("operation_type")!=="regular_payment"||!["approved","refunded"].includes(get("status"))||get("sub_unit").toLowerCase()!=="checkout pro"||
 !/^\d{1,20}$/.test(get("operation_id"))||amount!==s.total_centavos||fee===null||net===null||Math.abs(fee)>amount||
 net!==amount-Math.abs(fee)||!["marketplace_fee","shipping_cost","coupon_fee","financing_fee"].every(k=>money(k)===0)||
 !/^\d{1,3}$/.test(get("installments"))||Number(get("installments"))!==s.mensualidades)return null;
 return {importe_centavos:Math.abs(fee),operacion:get("operation_id")};
}
async function consultarComision(rpc,token,id){
 const call=(accion,extra={})=>rpc("hila_comision_reporte_prod",{p_reserva_id:id,p_accion:accion,...extra});
 const state=await call("consultar");
 const out=(estado,extra={})=>json(200,{ok:true,ambiente:"produccion",estado,...extra});
 if(state.estado==="verificado")return out("verificado",{importe_centavos:state.importe_centavos,evidencia:state.evidencia});
 if(state.estado==="revision")return out("revision");
 const get=async(path,opts={})=>fetch(MP+path,{method:opts.method||"GET",headers:{Authorization:"Bearer "+token,...(opts.body?{"Content-Type":"application/json"}:{})},...(opts.body?{body:JSON.stringify(opts.body)}:{}),redirect:"error",signal:AbortSignal.timeout(9000)});
 if(state.estado==="nuevo"){
  // Never overwrite merchant report configurations or activate scheduled notifications.
  const cfg=await get(REPORT+"/config");
  if(!cfg.ok)return out("configuracion");
  const d=(await cfg.json())?.documents?.data;
  if(!Array.isArray(d?.columns)||!requiredFeeFields.every(k=>d.columns.some(c=>c?.key===k)))return out("configuracion");
  const claim=await call("reclamar");if(claim.enviar!==true)return out("pendiente");
  try{
   const created=await get(REPORT+"/statements",{method:"POST",body:{file_format:"application/csv",filters:{creation_date:{range:{gte:state.desde,lte:state.hasta}}}}});
   if(!created.ok){await call("revision");return out("revision");}
   const data=await created.json();
   if(!recordUUID.test(data?.record_id||"")){await call("revision");return out("revision");}
   await call("asociar",{p_reporte_id:data.record_id});
   return out("pendiente");
  }catch{try{await call("revision");}catch{}return out("revision");}
 }
 if(state.estado==="solicitando")return out("pendiente");
 if(state.estado!=="pendiente"||!recordUUID.test(state.reporte_id||""))return out("revision");
 const path=REPORT+"/statements/"+encodeURIComponent(state.reporte_id);
 const st=await get(path);if(!st.ok)return out("pendiente");
 const data=await st.json();
 const reportStatus=data.status;
 if(reportStatus==="pending")return out("pendiente");
 if(reportStatus==="empty"||reportStatus==="failed"){await call("revision");return out("revision");}
 if(data.id!==state.reporte_id||reportStatus!=="available")return out("revision");
 const download=await get(path+"/download?format=CSV");if(download.status===409)return out("pendiente");if(!download.ok)return out("revision");
 const reader=download.body?.getReader();if(!reader)return out("revision");
 let size=0,raw="";const dec=new TextDecoder("utf-8",{fatal:true});
 try{for(;;){const {done,value}=await reader.read();if(done)break;size+=value.byteLength;if(size>2000000){await reader.cancel();return out("revision");}raw+=dec.decode(value,{stream:true});}raw+=dec.decode();}catch{return out("revision");}
 const fee=parseFeeReport(raw,state);
 if(!fee){await call("revision");return out("revision");}
 const verified=await call("verificar",{p_reporte_id:state.reporte_id,p_operacion:fee.operacion,p_importe:fee.importe_centavos});
 return verified.estado==="verificado"?out("verificado",{importe_centavos:verified.importe_centavos,evidencia:verified.evidencia}):out("revision");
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
  const b=JSON.parse(raw);if(!b||Object.keys(b).length!==2||!UUID.test(b.id)||!["consultar","iniciar","comision"].includes(b.accion))return fail(400,"Solicitud inválida.");
  const rpc=async(n,body)=>{const r=await fetch(PROJECT+"/rest/v1/rpc/"+n,{method:"POST",headers:{apikey:key,"Content-Type":"application/json"},body:JSON.stringify(body),redirect:"error",signal:AbortSignal.timeout(8000)});if(!r.ok)throw Error("RPC");const d=await r.json();if(d?.ok!==true||d.ambiente!=="produccion")throw Error("RPC");return d;};
  if(b.accion==="comision")return await consultarComision(rpc,token,b.id);
  const q=await rpc("hila_cancelacion_datos_prod",{p_id:b.id,p_reclamar:false});
  const pure=q.precio_original_centavos===0;
  const commercial=q.importe_comercial_centavos??q.importe_centavos;
  if(q.id!==b.id||!(pure?q.orden_id==="SALDO-"+q.referencia_externa?.slice(10)&&q.pago_id===null:realOrder(q.orden_id)&&realPayment(q.pago_id))||
  !/^hila-prod-[0-9a-f-]{36}$/.test(q.referencia_externa)||![q.importe_centavos,q.precio_original_centavos,q.pagado_cliente_centavos,q.devuelto_previo_centavos,commercial].every(Number.isSafeInteger)||
  q.importe_centavos<0||q.precio_original_centavos<0||q.pagado_cliente_centavos<q.precio_original_centavos||commercial<q.importe_centavos||q.devuelto_previo_centavos<0||q.devuelto_previo_centavos+q.importe_centavos>q.precio_original_centavos||
  !Array.isArray(q.previos)||!q.previos.every(x=>refOK(x.referencia)&&Number.isSafeInteger(x.importe)&&x.importe>0))return fail(409,"Caso inválido.");
  const out=(estado,extra={})=>json(200,{ok:true,ambiente:"produccion",estado,importe_centavos:commercial,pagado_cliente_centavos:q.pagado_cliente_centavos,mensualidades:q.mensualidades,...extra});
  const notify=async()=>{
   let state=q.correo_estado;
   try{
    const rk=Deno.env.get("RESEND_PROD_API_KEY")||"";
    if(Deno.env.get("HILA_PROD_EMAILS_READY")!=="true"||!/^re_[A-Za-z0-9_-]{10,}$/.test(rk))return state;
    const mail=await rpc("hila_cancelacion_correo_prod",{p_id:b.id,p_accion:"reclamar",p_proveedor:null});
    state=mail.correo_estado;if(mail.enviar!==true)return state;
    if(mail.saldo_nuevo_centavos>0){
     const code=await saldoCode(internal,b.id);
     if(!secureEqual(await hashCode(code),mail.saldo_codigo_hash)){
      const fin=await rpc("hila_cancelacion_correo_prod",{p_id:b.id,p_accion:"finalizar",p_proveedor:null});return fin.correo_estado;
     }
     mail.codigo=code;
    }
    // Only reproduce the original code if the private DB claim verified the
    // original owner, applied restitution and unexpired source. Verify its
    // deterministic hash again; on old keys or missing metadata, send the
    // existing instructions without a code. Never return it to the manager.
    delete mail.codigo_original;
    if(mail.saldo_restituido_centavos>0&&typeof mail.saldo_original_cancelacion_id==="string"&&
     UUID.test(mail.saldo_original_cancelacion_id)&&mail.saldo_original_cancelacion_id!==b.id&&
     typeof mail.saldo_original_codigo_hash==="string"&&/^[a-f0-9]{64}$/.test(mail.saldo_original_codigo_hash)&&
     Number.isFinite(Date.parse(mail.saldo_vigencia_original))&&Date.parse(mail.saldo_vigencia_original)>Date.now()){
     const original=await saldoCode(internal,mail.saldo_original_cancelacion_id);
     if(secureEqual(await hashCode(original),mail.saldo_original_codigo_hash))mail.codigo_original=original;
    }

    let id=null;
    try{
     const rr=await fetch("https://api.resend.com/emails",{method:"POST",headers:{Authorization:"Bearer "+rk,"Content-Type":"application/json","Idempotency-Key":"hila-cancel-"+b.id},body:JSON.stringify({from:"HILA · Sal a vivirlo <aventuras@hilasav.mx>",to:[mail.destinatario],...renderCancellation(mail)}),redirect:"error",signal:AbortSignal.timeout(7000)});
     if(rr.ok){const m=await rr.json();if(typeof m.id==="string")id=m.id;}
    }catch{}
    const fin=await rpc("hila_cancelacion_correo_prod",{p_id:b.id,p_accion:"finalizar",p_proveedor:id});state=fin.correo_estado;
   }catch{}
   return state;
  };
  if(q.estado==="aplicado")return out("aplicado",{correo_estado:await notify()});
  const url=pure?null:MP+"/v1/orders/"+encodeURIComponent(q.orden_id);
  const get=async()=>{const r=await fetch(url,{headers:{Authorization:"Bearer "+token},redirect:"error",signal:AbortSignal.timeout(7000)});if(r.status!==200)throw Error("MP");return r.json();};
  const apply=async(o)=>{
   const proof=q.importe_centavos===0?(pure||validate(o,q,false)?{id:null,amount:0}:null):validate(o,q,true);
   if(!proof)return out("revision");
   if(q.fuentes_v2===true){
    const code=await saldoCode(internal,b.id);
    await rpc("hila_cancelacion_aplicar_fuentes_prod",{p_id:b.id,p_ref:proof.id,p_importe_mp:proof.amount,p_codigo:code});
   }else await rpc("hila_cancelacion_aplicar_prod",{p_id:b.id,p_ref:proof.id,p_importe_mp:proof.amount});
   return out("aplicado",{correo_estado:await notify(),importe_mp_centavos:proof.amount});
  };
  const o=pure?null:await get();
  if(q.estado==="solicitado")return await apply(o);
  if(q.estado!=="preparado")return fail(409,"Caso no disponible.");
  const pre=pure?{multiple:false}:validate(o,q,false);
  if(!pre)return fail(409,"Mercado Pago no coincide con la compra o historial. No se envió dinero.");
  if(b.accion==="consultar")return out("preparado");
  if((q.solucion==="saldo"||q.precio_comercial_centavos>q.precio_original_centavos)&&Deno.env.get("HILA_PROD_SALDO_READY")!=="true")return fail(503,"Saldo no habilitado.");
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

