'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const code=fs.readFileSync(path.join(__dirname,'../supabase/functions/hila-verificar-checkout-qa/index.ts'),'utf8');
const id='1961de29-845c-448d-8580-c2afb365f198',orderId='ORDTSTQA123';
const env={SUPABASE_URL:'https://unzkrabfiwbwovsjsbyj.supabase.co',HILA_QA_KEY:'fake-qa-key-for-unit-test-only-123456789',MP_TEST_ACCESS_TOKEN:'fake-token',SUPABASE_SERVICE_ROLE_KEY:'fake-db-key'};
let handler,lookups=0,calls=0,writes=0,bound=orderId,confirmed=false,dynamic=false,released=false,releases=0;
const base={id:orderId,external_reference:'hila-checkout-qa-'+id,country_code:'MEX',currency:'MXN',total_amount:'20710.00',status:'processed',status_detail:'accredited',total_paid_amount:'22348.16',transactions:{payments:[{status:'processed',status_detail:'accredited',amount:'20710.00',paid_amount:'22348.16',payment_method:{type:'credit_card',installments:3,private:'never-return'}}]}};
let response=base;
vm.runInNewContext(code,{Deno:{env:{get:k=>env[k]},serve:h=>handler=h},Response,AbortSignal,TextDecoder,TextEncoder,crypto,fetch:async(url,options)=>{
  if(url.endsWith('/hila_consultar_checkout_prueba')){
    lookups++;assert.deepEqual(JSON.parse(options.body),{p_intento_id:id});
    return Response.json({ok:true,intento_id:id,orden_id:bound,confirmado:confirmed,dinamico:dynamic,liberado:released,cotizacion:{total_centavos:2071000,cantidad:2,moneda:'MXN',reservable:false}});
  }
  if(url.endsWith('/hila_liberar_checkout_dinamico_qa')){releases++;released=true;return Response.json({ok:true,liberado:true});}
  if(url.endsWith('/hila_confirmar_checkout_prueba')){
    writes++;assert.deepEqual(JSON.parse(options.body),{p_intento_id:id,p_orden_id:orderId,p_monto_centavos:2071000});
    const r={reserva_id:id,es_prueba:true,estado:'pagada',registro_participantes:2,formularios_habilitados:false,reserva_creada:!confirmed,reintento:confirmed};
    confirmed=true;return Response.json(r);
  }
  calls++;assert.equal(url,'https://api.mercadopago.com/v1/orders/'+orderId);assert.equal(options.method,'GET');return Response.json(response);
}});
const post=(body={intento_id:id},key=env.HILA_QA_KEY)=>handler(new Request('https://example.test',{method:'POST',headers:{'Content-Type':'application/json','x-hila-qa-key':key},body:JSON.stringify(body)}));
(async()=>{
  assert.equal((await post(undefined,'wrong')).status,403);
  assert.equal((await post({intento_id:id,orden_id:'ORDTSTOTHER'})).status,400);assert.equal(lookups,0);
  bound=null;assert.equal((await post()).status,409);assert.equal(calls,0);bound=orderId;
  const good=await(await post()).json();assert.equal(good.pago_prueba_verificado,true);assert.equal(good.confirmado_en_bd,false);assert.equal(good.total_mxn,'20710.00');assert.equal(writes,0);assert(!JSON.stringify(good).includes('never-return'));
  response={...base,status:'processing'};assert.equal((await(await post({intento_id:id,registrar_reserva_qa:true})).json()).pago_prueba_verificado,false);assert.equal(writes,0);
  response={...base,total_paid_amount:'22348.17'};const diff=await(await post()).json();assert.equal(diff.diagnostico.total_pagado_compatible,false);assert.equal(writes,0);
  response={...base,total_amount:'1000.00'};assert.equal((await post()).status,409);
  const credited=base.transactions.payments[0], failed={status:'failed',status_detail:'rejected_by_issuer',amount:'20710.00',paid_amount:null,confirmed_amount:null,payment_method:{type:'credit_card',installments:3}};
  response={...base,transactions:{payments:[failed,credited]}};
  const retried=await(await post()).json();assert.equal(retried.pago_prueba_verificado,true);assert.equal(retried.cantidad_transacciones,2);assert.equal(retried.diagnostico.otros_intentos_sin_cobro,true);assert.equal(writes,0);
  for(const other of [credited,{...failed,status:'processing'},{...failed,status:'refunded'},{...failed,paid_amount:'1.00'},{...failed,confirmed_amount:'1.00'},{...failed,paid_amount:'invalid'},{...failed,refunds:[{}]},{...failed,chargebacks:[{}]}]){
    response={...base,transactions:{payments:[other,credited]}};assert.equal((await(await post({intento_id:id,registrar_reserva_qa:true})).json()).pago_prueba_verificado,false);assert.equal(writes,0);
  }
  response={...base,transactions:{payments:[failed,credited]}};const r=await(await post({intento_id:id,registrar_reserva_qa:true})).json();assert.equal(r.registro_participantes,2);assert.equal(r.reserva_creada,true);assert.equal(r.confirmado_en_bd,true);
  const retry=await(await post({intento_id:id,registrar_reserva_qa:true})).json();assert.equal(retry.reintento,true);assert.equal(writes,2);
  dynamic=true;confirmed=false;response={...base,status:'expired',total_paid_amount:'1.00',transactions:{payments:[]}};await post();assert.equal(releases,0);
  response={...base,status:'processing',total_paid_amount:'0.00',transactions:{payments:[]}};await post();assert.equal(releases,0);
  response={...base,status:'expired',total_paid_amount:'0.00',transactions:{payments:[]}};const terminal=await(await post()).json();assert.equal(terminal.apartado_liberado,true);assert.equal(releases,1);
  response=base;assert.equal((await post({intento_id:id,registrar_reserva_qa:true})).status,409);assert.equal(writes,2);
  console.log('OK: diagnóstico privado checkout grupal, importe de servidor e inscripción explícita e idempotente.');
})().catch(e=>{console.error(e);process.exitCode=1});
