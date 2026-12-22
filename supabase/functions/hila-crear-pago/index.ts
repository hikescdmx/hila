// HILA-dev: orden aislada QA, no reserva cupos ni confirma pagos.
// No desplegar en producción. Mantener verificación JWT del gateway.
Deno.serve(async (req) => {
  const json = (status, body, extra = {}) => new Response(JSON.stringify(body), {
    status, headers: {"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store",...extra}
  });
  if (req.method !== "POST") return json(405,{ok:false,error:"Método no permitido"},{Allow:"POST"});
  const qaKey = Deno.env.get("HILA_QA_KEY");
  const token = Deno.env.get("MP_TEST_ACCESS_TOKEN");
  const project = Deno.env.get("SUPABASE_URL");
  if (!qaKey || qaKey.length<32 || !token || project !== "https://unzkrabfiwbwovsjsbyj.supabase.co") {
    return json(503,{ok:false,error:"Configuración de QA pendiente"});
  }
  // Una credencial exclusiva de QA, nunca una clave pública de Supabase.
  const supplied = req.headers.get("x-hila-qa-key") || "";
  if (supplied.length>256) return json(403,{ok:false,error:"Acceso QA denegado"});
  const digest = async s => new Uint8Array(await crypto.subtle.digest("SHA-256",new TextEncoder().encode(s)));
  const a = await digest(qaKey), b = await digest(supplied);
  let diff=0;
  for(let i=0;i<a.length;i++) diff |= a[i]^b[i];
  if(diff!==0) return json(403,{ok:false,error:"Acceso QA denegado"});
  // Solo permite un intento explícito de QA (UUID v4); reusar en caso de timeout.
  let input;
  try {
    if (!req.headers.get("content-type")?.toLowerCase().startsWith("application/json")) return json(415,{ok:false,error:"Se requiere application/json"});
    const reader=req.body?.getReader();
    if(!reader) return json(400,{ok:false,error:"Cuerpo requerido"});
    let size=0, raw="";
    const decoder=new TextDecoder();
    for(;;) {
      const {done,value}=await reader.read();
      if(done) break;
      size+=value.byteLength;
      if(size>512){await reader.cancel();return json(413,{ok:false,error:"Solicitud demasiado grande"});}
      raw+=decoder.decode(value,{stream:true});
    }
    input=JSON.parse(raw+decoder.decode());
    if(!input || typeof input!=="object" || Array.isArray(input) ||
       Object.keys(input).length!==1 || typeof input.intento_id!=="string" ||
       !/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(input.intento_id)) {
      return json(400,{ok:false,error:"Se requiere intento_id UUID v4; no se aceptan importes ni datos personales"});
    }
  } catch {return json(400,{ok:false,error:"JSON inválido"});}
  try {
    const modern=JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS")||"{}").default;
    const key=modern || Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if(!key) return json(503,{ok:false,error:"Configuración de base de datos pendiente"});
    const headers={apikey:key,...(modern?{}:{Authorization:"Bearer "+key})};
    const url=new URL("/rest/v1/salidas",project);
    url.searchParams.set("select","id,experiencia_id,venta_habilitada");
    const list=await fetch(url,{headers,signal:AbortSignal.timeout(8000)});
    if(!list.ok) return json(502,{ok:false,error:"No fue posible consultar catálogo"});
    const rows=await list.json();
    if(!Array.isArray(rows)||rows.length!==4||rows.some(s=>s.venta_habilitada!==false)) return json(409,{ok:false,error:"QA requiere catálogo de cuatro salidas con ventas cerradas"});
    const matches=rows.filter(s=>s.experiencia_id==="kay");
    if(matches.length!==1||typeof matches[0].id!=="string") return json(409,{ok:false,error:"Salida de QA no disponible"});
    const quote=await fetch(new URL("/rest/v1/rpc/hila_cotizar",project),{
      method:"POST",headers:{...headers,"Content-Type":"application/json"},
      body:JSON.stringify({p_salidas:[matches[0].id],p_cantidad:1}),signal:AbortSignal.timeout(8000)
    });
    if(!quote.ok) return json(502,{ok:false,error:"No fue posible cotizar"});
    const c=await quote.json();
    if(c?.moneda!=="MXN"||c.cantidad!==1||c.total_centavos!==100000||c.reservable!==false||
       c.salidas?.length!==1||c.salidas[0].experiencia_id!=="kay"||c.salidas[0].venta_habilitada!==false) {
      return json(409,{ok:false,error:"Cotización no coincide con escenario QA"});
    }
    const total=(c.total_centavos/100).toFixed(2);
    const reference="hila-qa-"+input.intento_id;
    const upstream=await fetch("https://api.mercadopago.com/v1/orders",{
      method:"POST",redirect:"error",headers:{
        Authorization:"Bearer "+token,"Content-Type":"application/json","X-Idempotency-Key":input.intento_id
      },
      body:JSON.stringify({
        type:"online",processing_mode:"manual",total_amount:total,external_reference:reference,
        payer:{email:"hila-qa@example.com"},
        items:[{title:"PRUEBA HILA - Kayak al amanecer",unit_price:total,quantity:1}]
      }),signal:AbortSignal.timeout(12000)
    });
    if(upstream.status!==201 && upstream.status!==200) {
      // No exponer respuesta cruda: puede contener datos o credenciales.
      return json(502,{ok:false,error:"Mercado Pago no creó la orden",estado_mp:upstream.status});
    }
    const order=await upstream.json();
    // El ejemplo oficial de pruebas usa ORDTST. Falla cerrado ante cualquier
    // orden que no se pueda identificar inequívocamente como la de QA.
    const amountIs = (value, expected) =>
      (typeof value==="string" && /^\d+(?:\.\d{1,2})?$/.test(value) || typeof value==="number" && Number.isFinite(value)) &&
      Number(value)===Number(expected);
    // Solo indicadores booleanos, nunca el objeto original, IDs, tokens o URLs.
    const checks={
      id_de_prueba:typeof order?.id==="string" && /^ORDTST[A-Z0-9]+$/.test(order.id),
      referencia_coincide:order?.external_reference===reference,
      moneda_mxn:order?.currency==="MXN",
      pais_mexico:order?.country_code==="MEX",
      estado_created:order?.status==="created",
      importe_coincide:amountIs(order?.total_amount,total),
      importe_pagado_compatible:order?.total_paid_amount==null || amountIs(order.total_paid_amount,0)
    };
    if(Object.values(checks).some(v=>!v)) {
      return json(502,{ok:false,error:"Orden no validada como prueba sin pagar; no continuar",
        diagnostico:checks,campos_presentes:{
          moneda:order?.currency!=null,pais:order?.country_code!=null,
          importe:order?.total_amount!=null,pago:order?.total_paid_amount!=null
        }});
    }
    // Una creación puede omitir total_paid_amount. No convertir null a cero:
    // consultar el estado actual del proveedor y exigir created, sin
    // transacciones de pago y sin importe pagado contradictorio.
    const noTransactions = o => {
      const t=o?.transactions;
      if(t==null) return true;
      if(typeof t!=="object" || Array.isArray(t)) return false;
      return Object.keys(t).every(k=>k==="payments") &&
        (t.payments==null || Array.isArray(t.payments) && t.payments.length===0);
    };
    const detailCompatible = o => o?.status_detail==null || o.status_detail==="" || o.status_detail==="created";
    if(!detailCompatible(order) || !noTransactions(order)) {
      return json(502,{ok:false,error:"La creación indica actividad de pago; no continuar"});
    }
    const statusResponse=await fetch("https://api.mercadopago.com/v1/orders/"+encodeURIComponent(order.id),{
      method:"GET",redirect:"error",headers:{Authorization:"Bearer "+token},signal:AbortSignal.timeout(10000)
    });
    if(statusResponse.status!==200) return json(502,{ok:false,error:"No se pudo verificar el estado de la orden",estado_mp:statusResponse.status});
    const current=await statusResponse.json();
    const verified={
      id_coincide:current?.id===order.id,
      referencia_coincide:current?.external_reference===reference,
      moneda_mxn:current?.currency==="MXN",
      pais_mexico:current?.country_code==="MEX",
      importe_coincide:amountIs(current?.total_amount,total),
      estado_created:current?.status==="created",
      detalle_compatible:detailCompatible(current),
      sin_transacciones:noTransactions(current),
      importe_pagado_compatible:current?.total_paid_amount==null || amountIs(current.total_paid_amount,0)
    };
    if(Object.values(verified).some(v=>!v)) {
      return json(502,{ok:false,error:"Consulta de orden no valida como prueba pendiente de pago",diagnostico:verified,
        estado_mp:["created","processed","action_required","processing","failed","refunded","canceled","expired","charged_back"].includes(current?.status)?current.status:"otro_o_ausente",
        detalle_mp:current?.status_detail==null||current.status_detail===""?"ausente":current.status_detail==="created"?"created":current.status_detail==="accredited"?"accredited":"otro"});
    }
    const checkout=new URL(order.checkout_url);
    if(checkout.origin!=="https://www.mercadopago.com.mx"||checkout.username||checkout.password||
       checkout.pathname!=="/checkout/v1/redirect"||checkout.searchParams.get("order_id")!==order.id) {
      return json(502,{ok:false,error:"URL de checkout no validada",diagnostico:{
        dominio_mexico:checkout.origin==="https://www.mercadopago.com.mx",ruta_checkout:checkout.pathname==="/checkout/v1/redirect",
        id_coincide:checkout.searchParams.get("order_id")===order.id,sin_credenciales:!checkout.username&&!checkout.password}});
    }
    return json(201,{ok:true,ambiente:"prueba",orden_id:order.id,estado:"created",
      total_mxn:total,checkout_url:checkout.href,reserva_creada:false,pago_confirmado:false,estado_verificado:true});
  } catch {
    return json(502,{ok:false,error:"No fue posible crear/verificar la orden. Reintenta con el mismo intento_id"});
  }
});
