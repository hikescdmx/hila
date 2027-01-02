// HILA: compatible con 019; saldo permanece cerrado hasta activación.
// HILA PROD | Private server-to-server Orders API bridge.
// Deploy ONLY in Hila-prod. The shared key is never sent to a browser.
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
function checkoutLink(o){
  try{
    const u=new URL(o.checkout_url);
    if(u.origin!=="https://www.mercadopago.com.mx"||u.username||u.password||
      u.pathname!=="/checkout/v1/redirect"||u.searchParams.getAll("order_id").length!==1||u.searchParams.get("order_id")!==o.id)return null;
    return u.href;
  }catch{return null;}
}
function newUnpaid(o){
  const t=o.transactions;
  return o.status==="created"&&[null,undefined,"","created"].includes(o.status_detail)&&
    zeroOrAbsent(o.total_paid_amount)&&noEntries(o.refunds)&&noEntries(o.chargebacks)&&
    (t==null||typeof t==="object"&&!Array.isArray(t)&&Object.keys(t).every(k=>k==="payments")&&noEntries(t.payments));
}
function validSnapshot(s,id){
  return s?.ok===true&&s.ambiente==="produccion"&&s.intento_id===id&&
    UUID.test(s.reserva_id)&&s.referencia_externa==="hila-prod-"+id&&s.moneda==="MXN"&&
    Number.isInteger(s.total_centavos)&&s.total_centavos>0&&s.total_centavos<=2147483647&&
    Number.isInteger(s.saldo_aplicado_centavos)&&s.saldo_aplicado_centavos>=0&&
    Number.isInteger(s.importe_mp_centavos)&&s.importe_mp_centavos>=0&&s.importe_mp_centavos+s.saldo_aplicado_centavos===s.total_centavos&&
    Number.isInteger(s.cantidad)&&s.cantidad>=1&&s.cantidad<=6&&
    Array.isArray(s.salidas)&&s.salidas.length>=1&&s.salidas.length<=4&&s.salidas.every(x=>UUID.test(x))&&
    (s.orden_id===null||(s.importe_mp_centavos>0&&realOrder(s.orden_id))||
      (s.importe_mp_centavos===0&&s.orden_id==="SALDO-"+id&&s.estado==="confirmado"));
}
Deno.serve(async request=>{
  if(request.method!=="POST")return fail(405,"Método no permitido.");
  const project=Deno.env.get("SUPABASE_URL");
  const internal=Deno.env.get("HILA_PROD_EDGE_KEY")||"";
  if(project!==PROJECT||internal.length<40)return fail(503,"Servidor no configurado.");
  if(!secureEqual(request.headers.get("x-hila-internal-key"),internal))return fail(401,"No autorizado.");
  const token=Deno.env.get("MP_PROD_ACCESS_TOKEN")||"";
  if(!token.startsWith("APP_USR-")||token.length<30)return fail(503,"Credencial de Mercado Pago no configurada.");
  let dbKey="";
  try{dbKey=JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS")||"{}").default||"";}catch{}
  if(!dbKey.startsWith("sb_secret_"))return fail(503,"Secret key moderna de Supabase no configurada.");
  let input;
  try{
    const raw=await request.text();
    if(raw.length>8192)return fail(413,"Solicitud demasiado grande.");
    input=JSON.parse(raw);
    if(!input||typeof input!=="object"||Array.isArray(input))throw Error();
  }catch{return fail(400,"Solicitud inválida.");}
  const rpc=async(name,body)=>{
    const r=await fetch(PROJECT+"/rest/v1/rpc/"+name,{method:"POST",redirect:"error",
      headers:{apikey:dbKey,"Content-Type":"application/json"},body:JSON.stringify(body),signal:AbortSignal.timeout(10000)});
    if(!r.ok)throw Error("RPC "+r.status);
    return r.json();
  };
  const mp=async(path,options={})=>{
    const r=await fetch(MP+path,{method:options.method||"GET",redirect:"error",
      headers:{Authorization:"Bearer "+token,...(options.body?{"Content-Type":"application/json","X-Idempotency-Key":options.id}:{})},
      ...(options.body?{body:JSON.stringify(options.body)}:{}),signal:AbortSignal.timeout(15000)});
    if(!r.ok)throw Error("MP "+r.status);
    return r.json();
  };
  try{
    if(input.accion==="diagnostico"){
      // READ ONLY. No order or payment is created and no account details returned.
      const a=await mp("/users/me");
      const mexico=a?.site_id==="MLM"||a?.country_id==="MX";
      const noTest=Array.isArray(a?.tags)&&!a.tags.includes("test_user");
      if(!mexico||!noTest||!a?.id)return fail(409,"Cuenta no validada como comercio de México.");
      return json(200,{ok:true,ambiente:"produccion",mercado_pago_conectado:true,cuenta_mexico:true,
        creacion_ordenes_habilitada:Deno.env.get("HILA_PROD_ORDERS_READY")==="true",orden_creada:false,cobro_real:false});
    }
    if(input.accion==="cotizar_saldo"){
      if(Deno.env.get("HILA_PROD_ORDERS_READY")!=="true"||Deno.env.get("HILA_PROD_SALDO_READY")!=="true")return fail(503,"Saldo no habilitado.");
      if(!Array.isArray(input.salidas)||input.salidas.length<1||input.salidas.length>4||!input.salidas.every(x=>typeof x==="string"&&UUID.test(x))||
       !Number.isInteger(input.cantidad)||input.cantidad<1||input.cantidad>6||typeof input.correo!=="string"||input.correo.length>254||
       typeof input.codigo!=="string"||!(/^[a-f0-9]{64}$/).test(input.codigo))return fail(400,"Saldo no disponible.");
      const q=await rpc("hila_saldo_cotizar_prod",{p_salidas:input.salidas,p_cantidad:input.cantidad,p_correo:input.correo,p_codigo:input.codigo});
      if(q?.ok!==true)return fail(409,"Saldo no disponible.");
      return json(200,q);
    }
    if(!["crear","verificar"].includes(input.accion))return fail(400,"Acción inválida.");
    if(!UUID.test(input.intento_id||""))return fail(400,"Identificador inválido.");
    const id=input.intento_id.toLowerCase();
    if(input.accion==="crear"){
      // Second launch switch independent of the database. Leave unset for now.
      if(Deno.env.get("HILA_PROD_ORDERS_READY")!=="true")return fail(503,"Ventas no habilitadas.");
      if(!Array.isArray(input.salidas)||input.salidas.length<1||input.salidas.length>4||
        !input.salidas.every(x=>typeof x==="string"&&UUID.test(x))||
        new Set(input.salidas.map(x=>x.toLowerCase())).size!==input.salidas.length||
        !Number.isInteger(input.cantidad)||input.cantidad<1||input.cantidad>6||
        !Number.isInteger(input.total_centavos)||input.total_centavos<=0||
        typeof input.nombre!=="string"||input.nombre.length>150||typeof input.correo!=="string"||input.correo.length>254)return fail(400,"Selección inválida.");
      const usarSaldo=Object.hasOwn(input,"codigo")||Object.hasOwn(input,"saldo_centavos");
      if(usarSaldo&&(Deno.env.get("HILA_PROD_SALDO_READY")!=="true"||
       typeof input.codigo!=="string"||!(/^[a-f0-9]{64}$/).test(input.codigo)||!Number.isInteger(input.saldo_centavos)||
       input.saldo_centavos<1||input.saldo_centavos>input.total_centavos))return fail(409,"Saldo no disponible.");
      const p=await rpc(usarSaldo?"hila_saldo_preparar_checkout_prod":"hila_preparar_checkout_prod",{p_intento_id:id,p_salidas:input.salidas,p_cantidad:input.cantidad,
        p_nombre:input.nombre,p_correo:input.correo,p_total_esperado:input.total_centavos,
        ...(usarSaldo?{p_codigo:input.codigo,p_saldo_esperado:input.saldo_centavos}:{})});
      if(p?.ok!==true)return fail(409,"Ventas cerradas o selección no disponible. Actualiza la cotización.");
      const s=await rpc("hila_consultar_intento_prod",{p_intento_id:id,p_orden_id:null});
      if(!validSnapshot(s,id)||s.total_centavos!==input.total_centavos||s.saldo_aplicado_centavos!==(usarSaldo?input.saldo_centavos:0)||s.cantidad!==input.cantidad||
        s.salidas.length!==input.salidas.length||!input.salidas.every(x=>s.salidas.includes(x.toLowerCase())))return fail(409,"Intención no validada.");
      if(s.estado==="confirmado")return json(200,{ok:true,estado:"confirmado",intento_id:id});
      if(!["preparado","orden_creada"].includes(s.estado)||s.estado_reserva!=="pendiente")return fail(409,"Estado requiere revisión.");
      if(s.importe_mp_centavos===0){
        const done=await rpc("hila_saldo_confirmar_total_prod",{p_intento_id:id});
        if(done?.ok!==true||done.estado_reserva!=="pagada")return fail(409,"Saldo requiere revisión.");
        return json(200,{ok:true,ambiente:"produccion",intento_id:id,estado:"confirmado",fuente:"saldo"});
      }
      let original,order;
      if(s.orden_id){order=await mp("/v1/orders/"+encodeURIComponent(s.orden_id));original=order;}
      else{
        if(typeof s.correo_comprador!=="string"||!s.correo_comprador.includes("@"))return fail(409,"Correo no validado.");
        const total=(s.importe_mp_centavos/100).toFixed(2);
        original=await mp("/v1/orders",{method:"POST",id,body:{
          type:"online",processing_mode:"manual",total_amount:total,external_reference:s.referencia_externa,
          payer:{email:s.correo_comprador},items:[{title:"HILA - "+s.salidas.length+" experiencia(s), "+s.cantidad+" participante(s)",unit_price:total,quantity:1}]
        }});
        if(!matches(original,s))return fail(502,"Orden recibida no coincide; conservar apartado y revisar.");
        order=await mp("/v1/orders/"+encodeURIComponent(original.id));
      }
      if(!matches(order,s)||order.id!==original.id)return fail(502,"No se verificó la orden; conservar apartado.");
      const bind=await rpc(s.saldo_aplicado_centavos>0?"hila_saldo_asociar_orden_prod":"hila_asociar_orden_prod",{p_intento_id:id,p_orden_id:order.id,p_referencia:s.referencia_externa,p_monto_centavos:s.importe_mp_centavos});
      if(bind?.ok!==true)return fail(409,"Vínculo de orden pendiente; no continuar.");
      if(!newUnpaid(order))return json(200,{ok:true,estado:"consultar",intento_id:id});
      const url=checkoutLink(original)||checkoutLink(order);
      if(!url)return fail(502,"URL de checkout no validada; conservar apartado.");
      return json(201,{ok:true,ambiente:"produccion",intento_id:id,estado:"created",total_centavos:s.total_centavos,importe_mp_centavos:s.importe_mp_centavos,checkout_url:url});
    }
    // Reconcile an order already linked by the backend. Never trust browser status.
    const s=await rpc("hila_consultar_intento_prod",{p_intento_id:id,p_orden_id:null});
    if(!validSnapshot(s,id))return fail(404,"Orden no localizada.");
    if(s.importe_mp_centavos===0){
      if(s.estado==="confirmado"&&s.orden_id==="SALDO-"+id&&s.estado_reserva==="pagada")
       return json(200,{ok:true,ambiente:"produccion",estado:"pagada",intento_id:id,confirmada:true,fuente:"saldo"});
      if(s.estado==="preparado"&&s.orden_id===null&&s.estado_reserva==="pendiente"){
        const done=await rpc("hila_saldo_confirmar_total_prod",{p_intento_id:id});
        if(done?.ok===true&&done.estado_reserva==="pagada")return json(200,{ok:true,ambiente:"produccion",estado:"pagada",intento_id:id,confirmada:true,fuente:"saldo"});
      }
      return fail(409,"Saldo requiere revisión.");
    }
    if(!realOrder(s.orden_id))return fail(404,"Orden no localizada.");
    const o=await mp("/v1/orders/"+encodeURIComponent(s.orden_id));
    if(!matches(o,s))return fail(409,"Orden no coincide; revisar.");
    if(terminalWithoutCharge(o)){
      const released=await rpc(s.saldo_aplicado_centavos>0?"hila_saldo_liberar_checkout_prod":"hila_liberar_checkout_prod",{p_intento_id:id,p_orden_id:s.orden_id,p_referencia:s.referencia_externa,p_monto_centavos:s.importe_mp_centavos,p_estado_terminal:o.status});
      if(released?.ok!==true)return fail(409,"Orden terminal requiere revisión; no liberar más cupos.");
      return json(200,{ok:true,ambiente:"produccion",estado:"liberado",intento_id:id,confirmada:false});
    }
    const a=approval(o,s);
    if(!a)return json(200,{ok:true,ambiente:"produccion",estado:"pendiente_revision",intento_id:id,confirmada:false});
    const done=await rpc(s.saldo_aplicado_centavos>0?"hila_saldo_confirmar_pago_prod":"hila_confirmar_pago_prod",{p_intento_id:id,p_orden_id:s.orden_id,p_referencia:s.referencia_externa,...a});
    if(done?.ok!==true)return fail(409,"Pago requiere revisión. No reintentar el cobro.");
    return json(200,{ok:true,ambiente:"produccion",estado:done.estado_reserva,intento_id:id,confirmada:done.estado_reserva==="pagada",fuente:s.saldo_aplicado_centavos>0?"mixto":"mercado_pago"});
  }catch{
    // Never expose raw provider errors, account data, credentials or payment details.
    return fail(502,"No fue posible verificar la operación. Conserva el mismo intento; no generes otro cobro.");
  }
});

