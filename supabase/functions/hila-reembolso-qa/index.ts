// HILA-dev. Solo devoluciones completas de órdenes ORDTST. Mantener JWT habilitado.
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
  const expected=q.importe_centavos;
  const output=estado=>reply(200,{ok:true,ambiente:"prueba",estado,importe_centavos:expected});
  if(q.estado==="confirmado")return output("confirmado");
  const url="https://api.mercadopago.com/v1/orders/"+encodeURIComponent(q.orden_id);
  const get=async()=>{const r=await fetch(url,{method:"GET",headers:{Authorization:"Bearer "+token},redirect:"error",signal:AbortSignal.timeout(8000)});if(r.status!==200)throw Error("Consulta MP");return r.json();};
  const cents=v=>{if(typeof v==="number"&&Number.isFinite(v))v=String(v);if(typeof v!=="string"||!/^\d{1,12}(?:\.\d{1,2})?$/.test(v))return null;const [w,f=""]=v.split(".");return Number(w)*100+Number(f.padEnd(2,"0"));};
  const empty=v=>v==null||Array.isArray(v)&&v.length===0;
  const baseOK=o=>o?.id===q.orden_id&&o.external_reference==="hila-checkout-qa-"+q.reserva_id&&o.country_code==="MEX"&&o.currency==="MXN"&&cents(o.total_amount)===expected;
  // Primera prueba estricta: solo una transacción, sin intereses, extras o reembolsos previos.
  const single=o=>Array.isArray(o?.transactions?.payments)&&o.transactions.payments.length===1?o.transactions.payments[0]:null;
  const paymentOK=p=>p&&/^PAY[A-Z0-9]{1,80}$/.test(p.id||"")&&cents(p.amount)===expected;
  const noChargeback=o=>empty(o.chargebacks)&&empty(o.transactions?.chargebacks)&&empty(single(o)?.chargebacks);
  const payable=o=>{const p=single(o);return baseOK(o)&&o.status==="processed"&&paymentOK(p)&&p.status==="processed"&&p.status_detail==="accredited"&&cents(p.paid_amount)===expected&&
   (o.total_paid_amount==null||cents(o.total_paid_amount)===expected)&&(p.confirmed_amount==null||cents(p.confirmed_amount)===expected)&&
   empty(o.refunds)&&empty(o.transactions?.refunds)&&empty(p.refunds)&&noChargeback(o);};
  const confirmed=o=>{const p=single(o),rs=o?.transactions?.refunds;if(!baseOK(o)||o.status!=="refunded"||!paymentOK(p)||!noChargeback(o)||!Array.isArray(rs)||rs.length!==1)return null;
   const r=rs[0];return r?.status==="processed"&&r.transaction_id===p.id&&cents(r.amount)===expected&&/^REF[A-Z0-9]{1,80}$/.test(r.id||"")?r.id:null;};
  const record=async(estado,ref=null)=>{const v=await rpc("hila_reembolso_resultado_qa",{p_id:b.id,p_orden_id:q.orden_id,p_importe_centavos:expected,p_estado:estado,p_referencia:ref},svcHeaders);
   if(v?.ok!==true||v.ambiente!=="prueba"||!["revision","confirmado"].includes(v.estado))throw Error("Registro de reembolso pendiente");return output(v.estado);};
  let o=await get();
  if(!baseOK(o))return fail(409,"Orden de prueba no coincide.");
  // Si ya hubo una intención, únicamente consultar. Jamás repetir el envío de dinero.
  if(q.estado!=="elegible"){const ref=confirmed(o);return record(ref?"confirmado":"revision",ref);}
  if(b.accion==="consultar")return output("elegible");
  if(!payable(o))return fail(409,"La primera prueba requiere un único pago acreditado sin diferencia de financiación ni devolución previa.");
  const claim=await prep("iniciar");
  if(claim?.ok!==true)return fail(409,claim?.error||"No se pudo autorizar el intento QA.");
  if(claim.ambiente!=="prueba"||claim.solicitud_id!==q.solicitud_id||claim.reserva_id!==q.reserva_id||claim.orden_id!==q.orden_id||claim.importe_centavos!==expected||claim.estado!=="solicitado"||claim.enviar!==true)return output(claim.estado==="confirmado"?"confirmado":"revision");
  // Se reclama UNA vez antes de realizar POST; en fallo de red solo se permite consultar.
  try{await fetch(url+"/refund",{method:"POST",headers:{Authorization:"Bearer "+token,"Content-Type":"application/json","X-Idempotency-Key":b.id},body:"{}",redirect:"error",signal:AbortSignal.timeout(10000)});}catch{}
  try{o=await get();}catch{return record("revision");}
  const ref=confirmed(o);return record(ref?"confirmado":"revision",ref);
 }catch{return fail(502,"No fue posible verificar el reembolso QA. Si ya se inició, utiliza Consultar estado; no crees otro intento.");}
});
