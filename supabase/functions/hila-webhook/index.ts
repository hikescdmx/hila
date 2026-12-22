// HILA-dev: receptor de notificaciones QA de Orders. Registra únicamente pagos acreditados de QA. No habilita formularios.
// Desactivar JWT exclusivamente para esta función después de configurar la firma secreta.
Deno.serve(async req => {
  const json=(status,body,extra={})=>new Response(JSON.stringify(body),{
    status,headers:{"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store",...extra}
  });
  if(req.method!=="POST")return json(405,{ok:false,error:"Método no permitido"},{Allow:"POST"});
  const secret=Deno.env.get("MP_TEST_WEBHOOK_SECRET"),token=Deno.env.get("MP_TEST_ACCESS_TOKEN");
  if(!secret||secret.length<16||!token||Deno.env.get("SUPABASE_URL")!=="https://unzkrabfiwbwovsjsbyj.supabase.co")
    return json(503,{ok:false,error:"Configuración QA pendiente"});
  const params=new URL(req.url).searchParams;
  const ids=params.getAll("data.id"),types=params.getAll("type");
  const id=ids[0]||"",requestId=req.headers.get("x-request-id")||"";
  const signature=req.headers.get("x-signature")||"";
  if(ids.length!==1||!/^[A-Za-z0-9]{1,80}$/.test(id)||!/^[A-Za-z0-9_-]{1,128}$/.test(requestId)||signature.length>512)
    return json(401,{ok:false,error:"Firma inválida"});
  const parts=signature.split(",").map(x=>x.trim());
  const tsParts=parts.filter(x=>x.startsWith("ts=")),v1Parts=parts.filter(x=>x.startsWith("v1="));
  const ts=tsParts[0]?.slice(3)||"",v1=v1Parts[0]?.slice(3)||"";
  if(tsParts.length!==1||v1Parts.length!==1||!/^\d{10}(?:\d{3})?$/.test(ts)||! /^[a-f0-9]{64}$/i.test(v1))
    return json(401,{ok:false,error:"Firma inválida"});
  const time=Number(ts)*(ts.length===10?1000:1);
  if(Math.abs(Date.now()-time)>300000)return json(401,{ok:false,error:"Firma fuera de ventana QA"});
  try{
    const encoder=new TextEncoder();
    const key=await crypto.subtle.importKey("raw",encoder.encode(secret),{name:"HMAC",hash:"SHA-256"},false,["verify"]);
    const mac=Uint8Array.from(v1.match(/../g),s=>parseInt(s,16));
    // Admitir ID exacto o su representación en minúsculas; ambos deben tener firma válida.
    let valid=false;
    for(const signedId of new Set([id,id.toLowerCase()])){
      const manifest="id:"+signedId+";request-id:"+requestId+";ts:"+ts+";";
      if(await crypto.subtle.verify("HMAC",key,mac,encoder.encode(manifest)))valid=true;
    }
    if(!valid)return json(401,{ok:false,error:"Firma inválida"});
    const report=(data)=>{
      const body={ok:true,ambiente:"prueba",firma_verificada:true,reserva_creada:false,reserva_registrada:false,registro_participantes:0,...data,formularios_habilitados:false};
      console.info(JSON.stringify({evento:"hila_webhook_qa",...body}));
      return json(200,body);
    };
    // No usar el cuerpo ni confiar en live_mode o importes enviados por el evento.
    const orderId=id.toUpperCase();
    if(types.length!==1||types[0]!=="order"||!/^ORDTST[A-Z0-9]{1,64}$/.test(orderId))
      return report({ignorada:true,pago_prueba_verificado:false});
    const result=await fetch("https://api.mercadopago.com/v1/orders/"+encodeURIComponent(orderId),{
      method:"GET",redirect:"error",headers:{Authorization:"Bearer "+token},signal:AbortSignal.timeout(10000)
    });
    if(result.status!==200)return json(502,{ok:false,firma_verificada:true,error:"No fue posible consultar la orden"});
    const order=await result.json();
    const cents=v=>{
      if(typeof v==="number"&&Number.isFinite(v))v=String(v);
      if(typeof v!=="string"||!/^\d{1,12}(?:\.\d{1,2})?$/.test(v))return null;
      const [whole,part=""]=v.split(".");
      return Number(whole)*100+Number(part.padEnd(2,"0"));
    };
    if(order?.id!==orderId||typeof order.external_reference!=="string"||
      !/^hila-qa-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(order.external_reference)||
      order.country_code!=="MEX"||order.currency!=="MXN"||cents(order.total_amount)!==100000)
      return report({ignorada:true,pago_prueba_verificado:false});
    const payments=order.transactions?.payments;
    const p=Array.isArray(payments)&&payments.length===1?payments[0]:null;
    // El importe de compra no cambia por financiarlo: paid_amount puede incluir intereses.
    const paid=cents(p?.paid_amount), totalPaid=cents(order.total_paid_amount);
    const installments=p?.payment_method?.installments;
    const financed=p?.payment_method?.type==="credit_card"&&Number.isInteger(installments)&&installments>=2&&installments<=12;
    const noEntries=v=>v==null||Array.isArray(v)&&v.length===0;
    const checks={
      estado_processed:order.status==="processed",
      detalle_compatible:order.status_detail==null||order.status_detail===""||order.status_detail==="accredited",
      una_transaccion:!!p,
      transaccion_acreditada:p?.status==="processed"&&p?.status_detail==="accredited",
      importe_transaccion:cents(p?.amount)===100000,
      importe_pagado:paid===100000||(paid!==null&&paid>100000&&financed),
      total_pagado_compatible:paid!==null&&(totalPaid===paid||(order.total_paid_amount==null&&paid===100000)),
      importe_confirmado_compatible:p?.confirmed_amount==null||cents(p.confirmed_amount)===100000||cents(p.confirmed_amount)===paid&&paid!==null,
      sin_reembolso:[order.refunds,order.transactions?.refunds,p?.refunds].every(noEntries),
      sin_contracargo:[order.chargebacks,order.transactions?.chargebacks,p?.chargebacks].every(noEntries)
    };
    const approved=Object.values(checks).every(Boolean);
    if(!approved)return report({ignorada:false,pago_prueba_verificado:false});
    // Solo una orden consultada directamente al proveedor y acreditada llega al RPC.
    // La referencia enviada por el webhook no es autoridad para vincular la reserva.
    const intento=order.external_reference.slice("hila-qa-".length);
    const modern=JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS")||"{}").default;
    const dbKey=modern || Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if(!dbKey)return json(503,{ok:false,firma_verificada:true,pago_prueba_verificado:true,error:"Configuración de registro QA pendiente"});
    const db=await fetch("https://unzkrabfiwbwovsjsbyj.supabase.co/rest/v1/rpc/hila_registrar_pago_prueba",{
      method:"POST",redirect:"error",
      headers:{apikey:dbKey,...(modern?{}:{Authorization:"Bearer "+dbKey}),"Content-Type":"application/json"},
      body:JSON.stringify({p_intento_id:intento,p_orden_id:orderId,p_monto_centavos:100000}),
      signal:AbortSignal.timeout(8000)
    });
    // Un fallo no confirma registro ni devuelve ACK exitoso: el proveedor puede reintentar.
    if(db.status!==200)return json(502,{ok:false,firma_verificada:true,pago_prueba_verificado:true,error:"Registro QA pendiente"});
    const registro=await db.json();
    if(registro?.reserva_id!==intento||registro.es_prueba!==true||registro.estado!=="pagada"||
      registro.registro_participantes!==1||registro.formularios_habilitados!==false||
      typeof registro.reserva_creada!=="boolean"||registro.reintento!==!registro.reserva_creada)
      return json(502,{ok:false,firma_verificada:true,pago_prueba_verificado:true,error:"Respuesta de registro QA no validada"});
    return report({ignorada:false,pago_prueba_verificado:true,reserva_registrada:true,
      reserva_creada:registro.reserva_creada,reintento:registro.reintento,registro_participantes:1});
  }catch{return json(502,{ok:false,error:"No fue posible validar la notificación"});}
});
