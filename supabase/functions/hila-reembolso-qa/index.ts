// HILA-dev. Devoluciones completas y primera devolución parcial de órdenes ORDTST. Mantener JWT habilitado.
// El operador se autentica mediante su JWT y el RPC valida su autorización.
Deno.serve(async req=>{
 const project="https://unzkrabfiwbwovsjsbyj.supabase.co";
 const reply=(status,body)=>new Response(JSON.stringify(body),{status,headers:{"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store"}});
 const fail=(status,error)=>reply(status,{ok:false,ambiente:"prueba",error});
 const token=Deno.env.get("MP_TEST_ACCESS_TOKEN"),bearer=req.headers.get("Authorization")||"",apikey=req.headers.get("apikey")||"";
 if(req.method!=="POST")return fail(405,"Método no permitido.");
 if(Deno.env.get("SUPABASE_URL")!==project||!token)return fail(503,"Configuración QA pendiente.");
 if(!/^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(bearer)||bearer.length>8199||!/^sb_publishable_[A-Za-z0-9_-]+$/.test(apikey))return fail(401,"Acceso administrativo requerido.");
 const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
 let b;
 try{
  if(!req.headers.get("content-type")?.toLowerCase().startsWith("application/json"))return fail(415,"Se requiere JSON.");
  const rd=req.body?.getReader();if(!rd)return fail(400,"Solicitud inválida.");
  let raw="",n=0;const dec=new TextDecoder();
  for(;;){const {done,value}=await rd.read();if(done)break;n+=value.byteLength;if(n>512){await rd.cancel();return fail(400,"Solicitud inválida.");}raw+=dec.decode(value,{stream:true});}
  b=JSON.parse(raw+dec.decode());
  if(!b||typeof b!=="object"||Array.isArray(b)||Object.keys(b).length!==2||!uuid.test(b.id||"")||!["iniciar","consultar"].includes(b.accion))return fail(400,"Solicitud inválida.");
 }catch{return fail(400,"Solicitud inválida.");}
 try{
  const modern=JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS")||"{}").default;
  const service=modern||Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if(!service)return fail(503,"Configuración QA pendiente.");
  const rpc=async(name,data,headers)=>{
   const r=await fetch(project+"/rest/v1/rpc/"+name,{method:"POST",headers:{...headers,"Content-Type":"application/json"},body:JSON.stringify(data),redirect:"error",signal:AbortSignal.timeout(7000)});
   if(r.status===401||r.status===403)return {ok:false,ambiente:"prueba",error:"Cuenta sin autorización",acceso:false};
   if(!r.ok)throw Error("RPC no disponible");return r.json();
  };
  const userHeaders={apikey,Authorization:bearer},svcHeaders={apikey:service,...(modern?{}:{Authorization:"Bearer "+service})};
  const prep=accion=>rpc("hila_manager_reembolso_preparar_qa",{p_id:b.id,p_accion:accion},userHeaders);
  const q=await prep("consultar");
  if(q?.ok!==true)return fail(q?.acceso===false?403:409,typeof q?.error==="string"?q.error:"Solicitud no elegible.");
  if(q.ambiente!=="prueba"||q.solicitud_id!==b.id||!uuid.test(q.reserva_id||"")||!/^ORDTST[A-Z0-9]{1,64}$/.test(q.orden_id||"")||!Number.isSafeInteger(q.importe_centavos)||q.importe_centavos<=0||!["elegible","solicitado","revision","confirmado"].includes(q.estado))return fail(502,"Respuesta de prueba no válida.");
  const expected=q.importe_centavos,original=q.precio_reserva_centavos,partial=q.tipo==='parcial';
  if(!Number.isSafeInteger(original)||original<expected||!['total','parcial'].includes(q.tipo)||partial!==(expected<original))return fail(502,"Instala el control de reembolsos parciales QA antes de continuar.");
  const prev=q.previos??[];
  if(!Array.isArray(prev)||prev.length>23||prev.some(r=>!r||!/^REF[A-Z0-9]{1,80}$/.test(r.referencia||"")||!/^PAY[A-Z0-9]{1,80}$/.test(r.transaccion||"")||!Number.isSafeInteger(r.importe)||r.importe<=0||!Number.isSafeInteger(r.pagado)||r.pagado<original||r.pagado>2147483647||!(r.meses===null||Number.isInteger(r.meses)&&r.meses>=1&&r.meses<=12))||new Set(prev.map(r=>r.referencia)).size!==prev.length||prev.some(r=>r.transaccion!==prev[0].transaccion||r.pagado!==prev[0].pagado||r.meses!==prev[0].meses))return fail(502,"Historial de devoluciones QA no válido.");
  const prevTotal=prev.reduce((sum,r)=>sum+r.importe,0);
  if(prev.length&&(!partial||prevTotal+expected>original))return fail(409,"El importe acumulado supera el precio HILA.");
  const output=(estado,meta={})=>reply(200,{ok:true,ambiente:"prueba",estado,importe_centavos:expected,precio_reserva_centavos:original,tipo:q.tipo,pagado_mp_centavos:meta.pagado_mp_centavos??q.pagado_mp_centavos??null,mensualidades_mp:meta.mensualidades_mp??q.mensualidades_mp??null,reembolso_mp_centavos:meta.reembolso_mp_centavos??q.reembolso_mp_centavos??null});
  if(q.estado==="confirmado")return output("confirmado");
  const url="https://api.mercadopago.com/v1/orders/"+encodeURIComponent(q.orden_id);
  const get=async()=>{const r=await fetch(url,{method:"GET",headers:{Authorization:"Bearer "+token},redirect:"error",signal:AbortSignal.timeout(8000)});if(r.status!==200)throw Error("Consulta MP");return r.json();};
  const cents=v=>{if(typeof v==="number"&&Number.isFinite(v))v=String(v);if(typeof v!=="string"||!/^\d{1,12}(?:\.\d{1,2})?$/.test(v))return null;const [w,f=""]=v.split(".");return Number(w)*100+Number(f.padEnd(2,"0"));};
  const empty=v=>v==null||Array.isArray(v)&&v.length===0;
  const baseOK=o=>o?.id===q.orden_id&&o.external_reference==="hila-checkout-qa-"+q.reserva_id&&o.country_code==="MEX"&&o.currency==="MXN"&&cents(o.total_amount)===original;
  // Una transacción acreditada; se admite financiación verificada por el proveedor.
  const entries=o=>Array.isArray(o?.transactions?.payments)&&o.transactions.payments.length>=1&&o.transactions.payments.length<=50?o.transactions.payments:null;
  const paymentId=p=>/^PAY[A-Z0-9]{1,80}$/.test(p?.id||"");
  const uniqueIds=ps=>!!ps&&ps.every(paymentId)&&new Set(ps.map(p=>p.id)).size===ps.length;
  const zeroOrAbsent=v=>v==null||cents(v)===0;
  // Same conservative retry rule as checkout: only terminal failed attempts with no charge.
  const failedWithoutCharge=p=>p?.status==="failed"&&zeroOrAbsent(p.paid_amount)&&zeroOrAbsent(p.confirmed_amount)&&empty(p.refunds)&&empty(p.chargebacks);
  const credited=o=>{const ps=entries(o);if(!uniqueIds(ps))return null;const paid=ps.filter(p=>p.status==="processed"&&(p.status_detail==="accredited"||prev.length>0&&p.status_detail==="partially_refunded"));return paid.length===1?paid[0]:null;};
  const othersSafe=(o,p)=>{const ps=entries(o);return uniqueIds(ps)&&!!p&&ps.some(x=>x.id===p.id)&&ps.every(x=>x.id===p.id||failedWithoutCharge(x));};
  const paymentOK=p=>p&&paymentId(p)&&cents(p.amount)===original;
  const noChargeback=o=>empty(o.chargebacks)&&empty(o.transactions?.chargebacks)&&!!entries(o)&&entries(o).every(p=>empty(p.chargebacks));
  const noRefunds=o=>empty(o.refunds)&&empty(o.transactions?.refunds)&&!!entries(o)&&entries(o).every(p=>empty(p.refunds));
  const matchesPrevious=(o,extra=0)=>{
   if(!prev.length)return extra===0?noRefunds(o):true;
   const rs=o?.transactions?.refunds;
   if(!Array.isArray(rs)||rs.length!==prev.length+extra||new Set(rs.map(r=>r?.id)).size!==rs.length||!empty(o.refunds)||!entries(o)?.every(p=>empty(p.refunds)))return false;
   return prev.every(r=>rs.some(a=>a?.id===r.referencia&&a.transaction_id===r.transaccion&&a.status==="processed"&&cents(a.amount)===r.importe));
  };
  const mxn=n=>n===null?'no disponible':(n/100).toFixed(2)+' MXN';
  const blocker=o=>{
   if(!baseOK(o))return "La orden de prueba no coincide con la reserva.";
   const ps=entries(o),p=credited(o),n=Array.isArray(o?.transactions?.payments)?o.transactions.payments.length:null;
   if(!uniqueIds(ps))return "No fue posible validar los identificadores de las transacciones de la orden.";
   if(!matchesPrevious(o))return "El historial del proveedor no coincide con las devoluciones conciliadas en HILA. No se enviará otra devolución.";
   if(!noChargeback(o))return "La orden presenta información de contracargo. Requiere revisión.";
   if(!p)return "La orden reporta "+n+" transacción(es), pero no existe exactamente un pago acreditado. Requiere revisión.";
   if(!othersSafe(o,p))return "Hay otro intento con estado incierto o indicios de cobro. No se iniciará un reembolso hasta conciliarlo.";
   if(o.status!=="processed"||!(prev.length?o.status_detail==="partially_refunded":o.status_detail==null||o.status_detail===""||o.status_detail==="accredited"))return "La orden no está en estado acreditado válido para esta prueba.";
   if(!/^PAY[A-Z0-9]{1,80}$/.test(p.id||""))return "Mercado Pago no proporcionó un identificador de transacción con el formato esperado.";
   if(cents(p.amount)!==original)return "Importe de transacción distinto del registrado: "+mxn(cents(p.amount))+". Reserva: "+mxn(original)+".";
   const paid=cents(p.paid_amount),installments=p?.payment_method?.installments;
   const financed=p?.payment_method?.type==="credit_card"&&Number.isInteger(installments)&&installments>=2&&installments<=12;
   if(paid===null||paid>2147483647||paid<original||paid>original&&!financed)return "Importe pagado incompatible con una financiación de tarjeta verificada: "+mxn(paid)+". Reserva: "+mxn(original)+".";
   if(prev.length&&(p.id!==prev[0].transaccion||paid!==prev[0].pagado||(Number.isInteger(installments)&&installments>=1&&installments<=12?installments:null)!==prev[0].meses))return "El pago original no coincide con las devoluciones conciliadas.";
   if(cents(o.total_paid_amount)!==paid&&!(o.total_paid_amount==null&&paid===original))return "El importe total pagado de la orden no coincide con la transacción: "+mxn(cents(o.total_paid_amount))+".";
   if(p.confirmed_amount!=null&&cents(p.confirmed_amount)!==original&&cents(p.confirmed_amount)!==paid)return "El importe confirmado no coincide: "+mxn(cents(p.confirmed_amount))+". Reserva: "+mxn(original)+".";
   return null;
  };
  const paymentMeta=p=>({pagado_mp_centavos:cents(p.paid_amount),mensualidades_mp:Number.isInteger(p.payment_method?.installments)&&p.payment_method.installments>=1&&p.payment_method.installments<=12?p.payment_method.installments:null,transaccion_mp_id:p.id});
  let observed={pagado_mp_centavos:q.pagado_mp_centavos??null,mensualidades_mp:q.mensualidades_mp??null,transaccion_mp_id:q.transaccion_mp_id??null};
  const confirmed=o=>{const ps=entries(o),p=ps?.find(x=>x.id===observed.transaccion_mp_id),rs=o?.transactions?.refunds;
   const final=prev.length>0&&prevTotal+expected===original;
   const statusOK=partial?o.status==="processed"&&o.status_detail==="partially_refunded"||final&&(o.status==="refunded"||o.status==="processed"&&o.status_detail==="refunded"):o.status==="refunded"||(o.status==="processed"&&o.status_detail==="refunded");
   // Refund confirmation is bound to the exact payment we authorized, never to a failed retry.
   if(!baseOK(o)||!statusOK||!paymentOK(p)||!othersSafe(o,p)||!noChargeback(o)||!Array.isArray(rs)||rs.length!==prev.length+1||!matchesPrevious(o,1)||!observed.transaccion_mp_id||observed.pagado_mp_centavos===null)return null;
   const r=rs.find(a=>!prev.some(p=>p.referencia===a?.id)),amount=cents(r?.amount);
   if(prev.length&&(p.id!==prev[0].transaccion||observed.pagado_mp_centavos!==prev[0].pagado||observed.mensualidades_mp!==prev[0].meses))return null;
   if(r?.status!=="processed"||r.transaction_id!==p.id||!/^REF[A-Z0-9]{1,80}$/.test(r.id||"")||
    (amount!==expected&&(partial||amount!==observed.pagado_mp_centavos)))return null;
   return {id:r.id,amount};
  };
  const record=async(estado,ref=null)=>{const v=await rpc("hila_reembolso_resultado_fin_qa",{p_id:b.id,p_orden_id:q.orden_id,p_importe_centavos:expected,p_estado:estado,p_referencia:ref?.id??null,p_reembolso_mp_centavos:ref?.amount??null},svcHeaders);
   if(v?.ok!==true||v.ambiente!=="prueba"||!["revision","confirmado"].includes(v.estado))throw Error("Registro de reembolso pendiente");return output(v.estado,{...observed,reembolso_mp_centavos:v.reembolso_mp_centavos??null});};
  let o=await get();
  if(!baseOK(o))return fail(409,"Orden de prueba no coincide.");
  // Si ya hubo una intención, únicamente consultar. Jamás repetir el envío de dinero.
  if(q.estado!=="elegible"){const ref=confirmed(o);return record(ref?"confirmado":"revision",ref);}
  const bloqueo=blocker(o);if(bloqueo)return fail(409,bloqueo);
  const metadata=paymentMeta(credited(o)),multiple=entries(o).length>1;
  if(b.accion==="consultar")return output("elegible",metadata);
  const claim=await prep("iniciar");
  if(claim?.ok!==true)return fail(409,claim?.error||"No se pudo autorizar el intento QA.");
  if(claim.ambiente!=="prueba"||claim.solicitud_id!==q.solicitud_id||claim.reserva_id!==q.reserva_id||claim.orden_id!==q.orden_id||claim.importe_centavos!==expected||claim.precio_reserva_centavos!==original||claim.tipo!==q.tipo||JSON.stringify(claim.previos??[])!==JSON.stringify(prev)||claim.estado!=="solicitado"||claim.enviar!==true)return output(claim.estado==="confirmado"?"confirmado":"revision");
  // Se guarda la instantánea autorizada del proveedor ANTES del único POST.
  const observedResult=await rpc("hila_reembolso_datos_pago_qa",{p_id:b.id,p_orden_id:q.orden_id,p_importe_centavos:expected,p_pagado_mp_centavos:metadata.pagado_mp_centavos,p_mensualidades:metadata.mensualidades_mp,p_transaccion:metadata.transaccion_mp_id},svcHeaders);
  if(observedResult?.ok!==true||observedResult.ambiente!=="prueba")throw Error("No se guardó la instantánea del pago");
  observed=metadata;
  // Se reclama UNA vez antes de realizar POST; en fallo de red solo se permite consultar.
  try{await fetch(url+"/refund",{method:"POST",headers:{Authorization:"Bearer "+token,"Content-Type":"application/json","X-Idempotency-Key":b.id},body:partial?JSON.stringify({transactions:[{id:metadata.transaccion_mp_id,amount:(expected/100).toFixed(2)}]}):multiple?JSON.stringify({transactions:[{id:metadata.transaccion_mp_id}]}):"{}",redirect:"error",signal:AbortSignal.timeout(10000)});}catch{}
  try{o=await get();}catch{return record("revision");}
  const ref=confirmed(o);return record(ref?"confirmado":"revision",ref);
 }catch{return fail(502,"No fue posible verificar el reembolso QA. Si ya se inició, utiliza Consultar estado; no crees otro intento.");}
});
