'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path'),{createHmac}=require('node:crypto');
const code=fs.readFileSync(path.join(__dirname,'../supabase/functions/hila-webhook/index.ts'),'utf8');
const orderId='ORDTSTQA123',requestId='qa-request-123',intento='12345678-1234-4123-8123-123456789abc';
const env={SUPABASE_URL:'https://unzkrabfiwbwovsjsbyj.supabase.co',MP_TEST_WEBHOOK_SECRET:'fake-webhook-secret-unit-test-only',MP_TEST_ACCESS_TOKEN:'fake-token',SUPABASE_SERVICE_ROLE_KEY:'fake-db-key'};
const base={id:orderId,external_reference:'hila-checkout-qa-'+intento,country_code:'MEX',currency:'MXN',total_amount:'20710.00',status:'processed',status_detail:'accredited',total_paid_amount:'20710.00',transactions:{payments:[{status:'processed',status_detail:'accredited',amount:'20710.00',paid_amount:'20710.00'}]}};
let handler,calls=0,lookups=0,writes=0,response=base,bound=orderId,regCount=2,saved=false;
vm.runInNewContext(code,{Deno:{env:{get:k=>env[k]},serve:h=>handler=h},Response,URL,AbortSignal,TextEncoder,crypto,console:{info:()=>{}},fetch:async(url,options)=>{
  if(url.endsWith('/hila_consultar_checkout_prueba')){
    lookups++;assert.deepEqual(JSON.parse(options.body),{p_intento_id:intento});
    return Response.json({ok:true,intento_id:intento,orden_id:bound,cotizacion:{total_centavos:2071000,cantidad:2,moneda:'MXN',reservable:false}});
  }
  if(url.endsWith('/hila_confirmar_checkout_prueba')){
    writes++;assert.deepEqual(JSON.parse(options.body),{p_intento_id:intento,p_orden_id:orderId,p_monto_centavos:2071000});
    return Response.json({reserva_id:intento,es_prueba:true,estado:'pagada',registro_participantes:regCount,formularios_habilitados:false,reserva_creada:!saved,reintento:saved});
  }
  calls++;assert.equal(url,'https://api.mercadopago.com/v1/orders/'+orderId);
  return Response.json(response);
}});
const post=()=>{const ts=String(Date.now()),mac=createHmac('sha256',env.MP_TEST_WEBHOOK_SECRET).update('id:'+orderId+';request-id:'+requestId+';ts:'+ts+';').digest('hex');return handler(new Request('https://example.test/?data.id='+orderId+'&type=order',{method:'POST',headers:{'x-request-id':requestId,'x-signature':'ts='+ts+',v1='+mac}}));};
(async()=>{
  response={...base,status:'created'};assert.equal((await(await post()).json()).pago_prueba_verificado,false);assert.equal(lookups,0);
  response=base;bound=null;assert.equal((await post()).status,502);assert.equal(writes,0);bound=orderId;
  response={...base,total_amount:'1000.00'};assert.equal((await(await post()).json()).ignorada,true);assert.equal(writes,0);
  response=base;const good=await(await post()).json();assert.equal(good.registro_participantes,2);assert.equal(good.reserva_creada,true);
  saved=true;assert.equal((await(await post()).json()).reintento,true);
  const financed={...base,total_paid_amount:'22000.00',transactions:{payments:[{...base.transactions.payments[0],paid_amount:'22000.00',payment_method:{type:'credit_card',installments:3}}]}};
  response=financed;assert.equal((await(await post()).json()).pago_prueba_verificado,true);
  response={...financed,transactions:{payments:[{...financed.transactions.payments[0],amount:'1000.00'}]}};assert.equal((await(await post()).json()).pago_prueba_verificado,false);assert.equal(writes,3);
  const credited=financed.transactions.payments[0],failed={status:'failed',amount:'20710.00',paid_amount:null,confirmed_amount:null};
  response={...financed,transactions:{payments:[failed,credited]}};
  assert.equal((await(await post()).json()).pago_prueba_verificado,true);assert.equal(writes,4);
  for(const other of [credited,{...failed,status:'processing'},{...failed,status:'refunded'},{...failed,paid_amount:'1.00'},{...failed,confirmed_amount:'1.00'},{...failed,paid_amount:'invalid'},{...failed,refunds:[{}]},{...failed,chargebacks:[{}]}]){
    response={...financed,transactions:{payments:[other,credited]}};
    assert.equal((await(await post()).json()).pago_prueba_verificado,false);assert.equal(writes,4);
  }
  response=base;regCount=1;assert.equal((await post()).status,502);
  console.log('OK: webhook múltiple consulta importe e intento, valida financiación y registra cantidad correcta.');
})().catch(e=>{console.error(e);process.exitCode=1});
