// HILA-dev: verificación manual del checkout múltiple QA; registra solo con autorización explícita.
// Mantener JWT del gateway. No publicar en producción.
Deno.serve(async req => {
  const json=(status,body,extra={})=>new Response(JSON.stringify(body),{
    status,headers:{"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store",...extra}
  });
  if(req.method!=="POST") return json(405,{ok:false,error:"Método no permitido"},{Allow:"POST"});
  const key=Deno.env.get("HILA_QA_KEY"), token=Deno.env.get("MP_TEST_ACCESS_TOKEN");
  if(!key||key.length<32||!token||Deno.env.get("SUPABASE_URL")!=="https://unzkrabfiwbwovsjsbyj.supabase.co") return json(503,{ok:false,error:"Configuración QA pendiente"});
  const provided=req.headers.get("x-hila-qa-key")||"";
  const autoKey=Deno.env.get("HILA_CHECKOUT_RECONCILIACION_KEY")||"", autoProvided=req.headers.get("x-hila-checkout-reconciliacion-key")||"";
  const hash=async s=>new Uint8Array(await crypto.subtle.digest("SHA-256",new TextEncoder().encode(s)));
  const same=async(a,b)=>{if(b.length>256)return false;const x=await hash(a),y=await hash(b);let d=0;for(let i=0;i<x.length;i++)d|=x[i]^y[i];return d===0;};
  const manualAuth=await same(key,provided);
  const autoAuth=autoKey.length>=32&&autoKey.length<=256&&autoKey!==key&&autoKey!==Deno.env.get("HILA_CORREOS_AUTO_KEY")&&await same(autoKey,autoProvided);
  if(!manualAuth&&!autoAuth)return json(403,{ok:false,error:"Acceso QA denegado"});
  const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
  let automatic=false, cancelable=false;
  let input;
  try{
    if(!req.headers.get("content-type")?.toLowerCase().startsWith("application/json")) return json(415,{ok:false,error:"Se requiere application/json"});
    const reader=req.body?.getReader();if(!reader)return json(400,{ok:false,error:"Cuerpo requerido"});
    let bytes=0,raw="";const decoder=new TextDecoder();
    for(;;){const {done,value}=await reader.read();if(done)break;bytes+=value.byteLength;
      if(bytes>512){await reader.cancel();return json(413,{ok:false,error:"Solicitud demasiado grande"});}
      raw+=decoder.decode(value,{stream:true});}
    input=JSON.parse(raw+decoder.decode());
    if(!input||typeof input!=="object"||Array.isArray(input))return json(400,{ok:false,error:"Solicitud inválida"});
    automatic=input.accion==="conciliar";
    if(automatic){
      if(!autoAuth||Object.keys(input).length!==1)return json(403,{ok:false,error:"Conciliación no autorizada"});
    }else if(!manualAuth||(Object.keys(input).length!==1&&(Object.keys(input).length!==2||input.registrar_reserva_qa!==true))||typeof input.intento_id!=="string"||!uuid.test(input.intento_id)){
      return json(400,{ok:false,error:"Se requiere intento_id UUID v4"});
    }
  }catch{return json(400,{ok:false,error:"JSON inválido"});}
  try{
    const project="https://unzkrabfiwbwovsjsbyj.supabase.co";
    const modern=JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS")||"{}").default;
    const dbKey=modern||Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if(!dbKey)return json(503,{ok:false,error:"Configuración QA pendiente"});
    const headers={apikey:dbKey,...(modern?{}:{Authorization:"Bearer "+dbKey}),"Content-Type":"application/json"};
    if(automatic){
      const picked=await fetch(project+"/rest/v1/rpc/hila_checkout_reconciliar_tomar_qa",{method:"POST",redirect:"error",headers,body:"{}",signal:AbortSignal.timeout(8000)});
      if(!picked.ok)return json(502,{ok:false,error:"Conciliación QA no disponible"});
      const next=await picked.json();
      if(next?.ok!==true||next.ambiente!=="prueba")return json(502,{ok:false,error:"Conciliación QA no válida"});
      if(next.sin_pendientes===true)return json(200,{ok:true,ambiente:"prueba",sin_pendientes:true});
      if(!uuid.test(next.intento_id||"")||typeof next.cancelable!=="boolean")return json(502,{ok:false,error:"Intento automático inválido"});
      input={intento_id:next.intento_id,registrar_reserva_qa:true};cancelable=next.cancelable;
    }
    const lookup=await fetch(project+"/rest/v1/rpc/hila_consultar_checkout_prueba",{
      method:"POST",redirect:"error",headers,body:JSON.stringify({p_intento_id:input.intento_id}),signal:AbortSignal.timeout(8000)
    });
    if(lookup.status!==200)return json(502,{ok:false,error:"No se pudo consultar intento QA"});
    const snapshot=await lookup.json();
    const expected=snapshot?.cotizacion?.total_centavos,quantity=snapshot?.cotizacion?.cantidad,orderId=snapshot?.orden_id;
    if(snapshot?.ok!==true||snapshot.intento_id!==input.intento_id||typeof orderId!=="string"||
      !/^ORDTST[A-Z0-9]{1,64}$/.test(orderId)||snapshot.cotizacion?.moneda!=="MXN"||
      snapshot.cotizacion?.reservable!==false||typeof snapshot.confirmado!=="boolean"||
      !Number.isInteger(expected)||expected<1||expected>2147483647||!Number.isInteger(quantity)||quantity<1||quantity>6)
      return json(409,{ok:false,error:"Intento QA no vinculado"});
    if(automatic&&(snapshot.dinamico!==true||snapshot.confirmado||snapshot.liberado===true))return json(200,{ok:true,ambiente:"prueba",sin_pendientes:true});
    const orderUrl="https://api.mercadopago.com/v1/orders/"+encodeURIComponent(orderId);
    const getOrder=async()=>{const response=await fetch(orderUrl,{method:"GET",redirect:"error",headers:{Authorization:"Bearer "+token},signal:AbortSignal.timeout(10000)});if(response.status!==200)throw Error("Consulta MP");return response.json();};
    let order;
    if(automatic){order=await getOrder();}else{
      const result=await fetch(orderUrl,{method:"GET",redirect:"error",headers:{Authorization:"Bearer "+token},signal:AbortSignal.timeout(10000)});
      if(result.status!==200)return json(502,{ok:false,error:"No fue posible consultar la orden",estado_mp:result.status});
      order=await result.json();
    }
    const cents=v=>{
      if(typeof v==="number"&&Number.isFinite(v)) v=String(v);
      if(typeof v!=="string"||!/^\d{1,12}(?:\.\d{1,2})?$/.test(v))return null;
      const [whole,part=""]=v.split(".");
      return Number(whole)*100+Number(part.padEnd(2,"0"));
    };
    const verifyOrder=o=>({
      id_coincide:o?.id===orderId,
      referencia_coincide:o?.external_reference==="hila-checkout-qa-"+input.intento_id,
      pais_mexico:o?.country_code==="MEX",
      moneda_mxn:o?.currency==="MXN",
      importe_coincide:cents(o?.total_amount)===expected
    });
    let verified=verifyOrder(order);
    if(Object.values(verified).some(v=>!v)) return json(409,{ok:false,error:"Orden no coincide con prueba HILA",diagnostico:verified});
    const zeroOrAbsent=v=>v==null||cents(v)===0;
    const noEntries=v=>v==null||Array.isArray(v)&&v.length===0;
    const noCharge=o=>{
      const t=o?.transactions, ps=t?.payments;
      if(t!=null&&(typeof t!=="object"||Array.isArray(t)||!Object.keys(t).every(k=>k==="payments")||ps!=null&&!Array.isArray(ps)))return false;
      const attempts=Array.isArray(ps)?ps:[];
      return zeroOrAbsent(o?.total_paid_amount)&&attempts.every(p=>["failed","canceled","expired"].includes(p?.status)&&zeroOrAbsent(p?.paid_amount)&&zeroOrAbsent(p?.confirmed_amount))&&[o?.refunds,o?.chargebacks,...attempts.flatMap(p=>[p?.refunds,p?.chargebacks])].every(noEntries);
    };
    if(automatic&&cancelable&&["created","action_required"].includes(order.status)&&noCharge(order)){
      // The provider decides whether the order can still be canceled. The response by itself never releases seats.
      // An idempotent cancellation may race with payment; always re-read the order before deciding.
      try{await fetch(orderUrl+"/cancel",{method:"POST",redirect:"error",headers:{Authorization:"Bearer "+token,"X-Idempotency-Key":"hila-qa-cancel-"+input.intento_id},signal:AbortSignal.timeout(10000)});}catch{}
      order=await getOrder();
      verified=verifyOrder(order);
      if(Object.values(verified).some(v=>!v))return json(409,{ok:false,error:"Orden posterior a cancelación no coincide con QA"});
    }
    const payments=order.transactions?.payments;
    const entries=Array.isArray(payments)?payments:[];
    const credited=entries.filter(t=>t?.status==="processed"&&t?.status_detail==="accredited");
    const p=credited.length===1?credited[0]:null;
    // A failed retry is harmless only if it was never paid or confirmed.
    const otherAttemptsSafe=!!p&&entries.length<=50&&entries.every(t=>t===p||
      t?.status==="failed"&&zeroOrAbsent(t.paid_amount)&&zeroOrAbsent(t.confirmed_amount));
    // El importe de compra no cambia por financiarlo: paid_amount puede incluir intereses.
    const paid=cents(p?.paid_amount), totalPaid=cents(order.total_paid_amount);
    const installments=p?.payment_method?.installments;
    const financed=p?.payment_method?.type==="credit_card"&&Number.isInteger(installments)&&installments>=2&&installments<=12;
    const checks={
      estado_processed:order.status==="processed",
      detalle_compatible:order.status_detail==null||order.status_detail===""||order.status_detail==="accredited",
      una_transaccion_acreditada:credited.length===1,
      otros_intentos_sin_cobro:otherAttemptsSafe,
      transaccion_acreditada:p?.status==="processed"&&p?.status_detail==="accredited",
      importe_transaccion:cents(p?.amount)===expected,
      importe_pagado:paid===expected||(paid!==null&&paid>expected&&financed),
      total_pagado_compatible:paid!==null&&(totalPaid===paid||(order.total_paid_amount==null&&paid===expected)),
      importe_confirmado_compatible:p?.confirmed_amount==null||cents(p.confirmed_amount)===expected||cents(p.confirmed_amount)===paid&&paid!==null,
      sin_reembolso:[order.refunds,order.transactions?.refunds,...entries.map(t=>t?.refunds)].every(noEntries),
      sin_contracargo:[order.chargebacks,order.transactions?.chargebacks,...entries.map(t=>t?.chargebacks)].every(noEntries)
    };
    const approved=Object.values(checks).every(Boolean);
    // Diagnóstico privado: solo importes numéricos de esta orden QA validada.
    // No devuelve objeto de proveedor, datos de tarjeta, identidad ni secretos.
    const pesos=v=>{const n=cents(v);return n==null?null:(n/100).toFixed(2);};
    const safeStatus=s=>typeof s==="string"&&["created","processed","accredited","processing","action_required","pending","approved","failed","refunded","canceled","expired","charged_back","partially_refunded","pending_review_manual","pending_contingency","in_process","rejected"].includes(s)?s:s==null||s===""?"ausente":"otro";
    const montos={
      orden_mxn:pesos(order.total_amount),
      transaccion_mxn:pesos(p?.amount),
      pagado_transaccion_mxn:pesos(p?.paid_amount),
      pagado_total_mxn:pesos(order.total_paid_amount),
      confirmado_mxn:pesos(p?.confirmed_amount),
      mensualidad_mxn:pesos(p?.installment_amount),
      mensualidades:Number.isInteger(installments)&&installments>=1&&installments<=120?installments:null,
      tarjeta_credito:p?.payment_method?.type==="credit_card"
    };
    // Mostrar únicamente una vista acotada y sin datos personales para investigar órdenes con más de un pago.
    const cantidadTransacciones=Array.isArray(payments)?payments.length:null;
    const transacciones=Array.isArray(payments)?payments.slice(0,12).map(t=>({
      estado:safeStatus(t?.status),detalle:safeStatus(t?.status_detail),
      importe_mxn:pesos(t?.amount),pagado_mxn:pesos(t?.paid_amount),confirmado_mxn:pesos(t?.confirmed_amount),
      tarjeta_credito:t?.payment_method?.type==="credit_card",
      mensualidades:Number.isInteger(t?.payment_method?.installments)&&t.payment_method.installments>=1&&t.payment_method.installments<=120?t.payment_method.installments:null,
      sin_reembolso:noEntries(t?.refunds),sin_contracargo:noEntries(t?.chargebacks)
    })):[];
    let liberado=snapshot.liberado===true;
    // Nunca liberar por el reloj local. Solo por estado terminal consultado al proveedor, sin indicios de pago.
    const terminal=["canceled","expired"].includes(order.status);
    const sinCobro=noCharge(order);
    if(snapshot.dinamico===true&&!snapshot.confirmado&&!liberado&&terminal&&sinCobro){
      const freed=await fetch(project+"/rest/v1/rpc/hila_liberar_checkout_dinamico_qa",{method:"POST",redirect:"error",headers,body:JSON.stringify({p_intento_id:input.intento_id,p_orden_id:orderId,p_monto_centavos:expected,p_estado:order.status}),signal:AbortSignal.timeout(8000)});
      if(!freed.ok||(await freed.json())?.liberado!==true)return json(502,{ok:false,error:"Liberación QA pendiente"});
      liberado=true;
    }
    if(approved&&liberado)return json(409,{ok:false,error:"Pago tardío: requiere revisión manual. No se confirmó otra reserva."});
    let registroQA={reserva_registrada:snapshot.confirmado,reserva_creada:false,reintento:false,registro_participantes:snapshot.confirmado?quantity:0};
    if(approved&&input.registrar_reserva_qa===true){
      const db=await fetch("https://unzkrabfiwbwovsjsbyj.supabase.co/rest/v1/rpc/hila_confirmar_checkout_prueba",{
        method:"POST",redirect:"error",
        headers,
        body:JSON.stringify({p_intento_id:input.intento_id,p_orden_id:orderId,p_monto_centavos:expected}),
        signal:AbortSignal.timeout(8000)
      });
      if(db.status!==200)return json(502,{ok:false,pago_prueba_verificado:true,error:"Registro QA pendiente"});
      const registro=await db.json();
      if(registro?.reserva_id!==input.intento_id||registro.es_prueba!==true||registro.estado!=="pagada"||
        registro.registro_participantes!==quantity||registro.formularios_habilitados!==false||
        typeof registro.reserva_creada!=="boolean"||registro.reintento!==!registro.reserva_creada)
        return json(502,{ok:false,pago_prueba_verificado:true,error:"Respuesta de registro QA no validada"});
      registroQA={reserva_registrada:true,reserva_creada:registro.reserva_creada,reintento:registro.reintento,registro_participantes:quantity};
    }
    if(automatic)return json(200,{ok:true,ambiente:"prueba",confirmada:snapshot.confirmado||registroQA.reserva_registrada,liberada:liberado,estado:safeStatus(order.status)});
    return json(200,{ok:true,ambiente:"prueba",orden_id:orderId,
      estado_mp:["created","processed","action_required","processing","failed","refunded","canceled","expired","charged_back"].includes(order.status)?order.status:"otro",
      total_mxn:(expected/100).toFixed(2),cantidad:quantity,confirmado_en_bd:snapshot.confirmado||registroQA.reserva_registrada,pago_prueba_verificado:approved,diagnostico:checks,montos,cantidad_transacciones:cantidadTransacciones,transacciones,detalle_orden:safeStatus(order.status_detail),estado_transaccion:safeStatus(p?.status),detalle_transaccion:safeStatus(p?.status_detail),
      ...registroQA,apartado_liberado:liberado,formularios_habilitados:false});
  }catch{return json(502,{ok:false,error:"No fue posible validar la orden"});}
});
