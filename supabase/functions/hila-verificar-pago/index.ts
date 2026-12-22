// HILA-dev: verificación manual de una orden QA, no escribe ni confirma reservas.
// Mantener JWT del gateway. No publicar en producción.
Deno.serve(async req => {
  const json=(status,body,extra={})=>new Response(JSON.stringify(body),{
    status,headers:{"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store",...extra}
  });
  if(req.method!=="POST") return json(405,{ok:false,error:"Método no permitido"},{Allow:"POST"});
  const key=Deno.env.get("HILA_QA_KEY"), token=Deno.env.get("MP_TEST_ACCESS_TOKEN");
  if(!key||key.length<32||!token||Deno.env.get("SUPABASE_URL")!=="https://unzkrabfiwbwovsjsbyj.supabase.co") return json(503,{ok:false,error:"Configuración QA pendiente"});
  const provided=req.headers.get("x-hila-qa-key")||"";
  if(provided.length>256) return json(403,{ok:false,error:"Acceso QA denegado"});
  const hash=async s=>new Uint8Array(await crypto.subtle.digest("SHA-256",new TextEncoder().encode(s)));
  const a=await hash(key), b=await hash(provided);
  let diff=0;for(let i=0;i<a.length;i++)diff|=a[i]^b[i];
  if(diff) return json(403,{ok:false,error:"Acceso QA denegado"});
  let input;
  try{
    if(!req.headers.get("content-type")?.toLowerCase().startsWith("application/json")) return json(415,{ok:false,error:"Se requiere application/json"});
    const reader=req.body?.getReader();if(!reader)return json(400,{ok:false,error:"Cuerpo requerido"});
    let bytes=0,raw="";const decoder=new TextDecoder();
    for(;;){const {done,value}=await reader.read();if(done)break;bytes+=value.byteLength;
      if(bytes>512){await reader.cancel();return json(413,{ok:false,error:"Solicitud demasiado grande"});}
      raw+=decoder.decode(value,{stream:true});}
    input=JSON.parse(raw+decoder.decode());
    if(!input||typeof input!=="object"||Array.isArray(input)||Object.keys(input).length!==2||
      typeof input.orden_id!=="string"||!/^ORDTST[A-Z0-9]{1,64}$/.test(input.orden_id)||
      typeof input.intento_id!=="string"||!/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(input.intento_id)){
      return json(400,{ok:false,error:"Se requiere orden_id ORDTST e intento_id UUID v4"});
    }
  }catch{return json(400,{ok:false,error:"JSON inválido"});}
  try{
    const result=await fetch("https://api.mercadopago.com/v1/orders/"+encodeURIComponent(input.orden_id),{
      method:"GET",redirect:"error",headers:{Authorization:"Bearer "+token},signal:AbortSignal.timeout(10000)
    });
    if(result.status!==200)return json(502,{ok:false,error:"No fue posible consultar la orden",estado_mp:result.status});
    const order=await result.json();
    const cents=v=>{
      if(typeof v==="number"&&Number.isFinite(v)) v=String(v);
      if(typeof v!=="string"||!/^\d{1,12}(?:\.\d{1,2})?$/.test(v))return null;
      const [whole,part=""]=v.split(".");
      return Number(whole)*100+Number(part.padEnd(2,"0"));
    };
    const verified={
      id_coincide:order?.id===input.orden_id,
      referencia_coincide:order?.external_reference==="hila-qa-"+input.intento_id,
      pais_mexico:order?.country_code==="MEX",
      moneda_mxn:order?.currency==="MXN",
      importe_coincide:cents(order?.total_amount)===100000
    };
    if(Object.values(verified).some(v=>!v)) return json(409,{ok:false,error:"Orden no coincide con prueba HILA",diagnostico:verified});
    const payments=order?.transactions?.payments;
    // No inferir una acreditación a partir de la pantalla o del estado aislado.
    // Solo una transacción, explícitamente procesada y acreditada, por el total.
    const p=Array.isArray(payments)&&payments.length===1?payments[0]:null;
    const checks={
      estado_processed:order.status==="processed",
      detalle_compatible:order.status_detail==null||order.status_detail===""||order.status_detail==="accredited",
      una_transaccion:!!p,
      transaccion_acreditada:p?.status==="processed"&&p?.status_detail==="accredited",
      importe_pagado:cents(p?.paid_amount)===100000,
      total_pagado_compatible:order.total_paid_amount==null||cents(order.total_paid_amount)===100000,
      sin_reembolso:order.refunds==null||Array.isArray(order.refunds)&&order.refunds.length===0
    };
    const approved=Object.values(checks).every(Boolean);
    // Diagnóstico privado: solo importes numéricos de esta orden QA validada.
    // No devuelve objeto de proveedor, datos de tarjeta, identidad ni secretos.
    const pesos=v=>{const n=cents(v);return n==null?null:(n/100).toFixed(2);};
    const installments=p?.payment_method?.installments;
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
    return json(200,{ok:true,ambiente:"prueba",orden_id:input.orden_id,
      estado_mp:["created","processed","action_required","processing","failed","refunded","canceled","expired","charged_back"].includes(order.status)?order.status:"otro",
      total_mxn:"1000.00",pago_prueba_verificado:approved,diagnostico:checks,montos,
      reserva_creada:false,formularios_habilitados:false});
  }catch{return json(502,{ok:false,error:"No fue posible validar la orden"});}
});
