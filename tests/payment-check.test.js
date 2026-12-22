'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const code=fs.readFileSync(path.join(__dirname,'../supabase/functions/hila-verificar-pago/index.ts'),'utf8');
const id='1961de29-845c-448d-8580-c2afb365f198',orderId='ORDTSTQA123';
const env={SUPABASE_URL:'https://unzkrabfiwbwovsjsbyj.supabase.co',HILA_QA_KEY:'fake-qa-key-for-unit-test-only-123456789',MP_TEST_ACCESS_TOKEN:'fake-token',SUPABASE_SERVICE_ROLE_KEY:'fake-db-key'};
let handler,calls=0,dbCalls=0;
const base={id:orderId,external_reference:'hila-qa-'+id,country_code:'MEX',currency:'MXN',total_amount:'1000.00',status:'processed',status_detail:'accredited',total_paid_amount:'1000.00',transactions:{payments:[{status:'processed',status_detail:'accredited',amount:'1000.00',paid_amount:'1000.00',private:'never return'}]}};
let response=base;
vm.runInNewContext(code,{Deno:{env:{get:k=>env[k]},serve:h=>handler=h},Response,AbortSignal,TextDecoder,TextEncoder,crypto,fetch:async(url,options)=>{
  if(url===env.SUPABASE_URL+'/rest/v1/rpc/hila_registrar_pago_prueba'){
    dbCalls++;assert.equal(options.method,'POST');assert.equal(options.headers.apikey,env.SUPABASE_SERVICE_ROLE_KEY);
    assert.deepEqual(JSON.parse(options.body),{p_intento_id:id,p_orden_id:orderId,p_monto_centavos:100000});
    return Response.json({reserva_id:id,es_prueba:true,estado:'pagada',registro_participantes:1,formularios_habilitados:false,reserva_creada:dbCalls===1,reintento:dbCalls!==1});
  }
  calls++;assert.equal(url,'https://api.mercadopago.com/v1/orders/'+orderId);assert.equal(options.method,'GET');assert.equal(options.headers.Authorization,'Bearer fake-token');return Response.json(response);
}});
const post=(body={orden_id:orderId,intento_id:id},key=env.HILA_QA_KEY)=>handler(new Request('https://example.test',{method:'POST',headers:{'Content-Type':'application/json','x-hila-qa-key':key},body:JSON.stringify(body)}));
(async()=>{
  assert.equal((await post(undefined,'wrong')).status,403);
  assert.equal((await post({orden_id:'ORDLIVE1',intento_id:id})).status,400);assert.equal(calls,0);
  const good=await(await post()).json();assert.equal(good.pago_prueba_verificado,true);assert.equal(good.formularios_habilitados,false);assert(!JSON.stringify(good).includes('never return'));
  response={...base,total_paid_amount:'1079.10',transactions:{payments:[{status:'processed',status_detail:'accredited',amount:'1000.00',paid_amount:'1079.10',payment_method:{type:'credit_card',installments:3,token:'never return secret'}}]}};
  const finance=await(await post()).json();assert.equal(finance.pago_prueba_verificado,true);
  assert.deepEqual(finance.montos,{orden_mxn:'1000.00',transaccion_mxn:'1000.00',pagado_transaccion_mxn:'1079.10',pagado_total_mxn:'1079.10',confirmado_mxn:null,mensualidad_mxn:null,mensualidades:3,tarjeta_credito:true});
  assert(!JSON.stringify(finance).includes('never return secret'));
  assert.equal(dbCalls,0);
  const financed=response, reconcile={orden_id:orderId,intento_id:id,registrar_reserva_qa:true};
  const registered=await(await post(reconcile)).json();assert.equal(registered.reserva_registrada,true);assert.equal(registered.reserva_creada,true);assert.equal(registered.registro_participantes,1);assert.equal(registered.formularios_habilitados,false);
  const retry=await(await post(reconcile)).json();assert.equal(retry.reintento,true);assert.equal(retry.reserva_creada,false);
  assert.equal((await post({...reconcile,registrar_reserva_qa:false})).status,400);
  for(const fields of [{amount:'999.00'},{paid_amount:'999.00'},{payment_method:{type:'debit_card',installments:3}},{payment_method:{type:'credit_card',installments:1}},{confirmed_amount:'999.00'},{refunds:[{}]},{chargebacks:[{}]}]){
    response={...financed,transactions:{payments:[{...financed.transactions.payments[0],...fields}]}};
    assert.equal((await(await post(reconcile)).json()).pago_prueba_verificado,false);
  }
  response={...financed,total_paid_amount:'1000.00'};assert.equal((await(await post(reconcile)).json()).pago_prueba_verificado,false);
  response={...financed,total_paid_amount:undefined};assert.equal((await(await post(reconcile)).json()).pago_prueba_verificado,false);
  assert.equal(dbCalls,2);
  response={...base,total_paid_amount:undefined,status_detail:undefined};assert.equal((await(await post()).json()).pago_prueba_verificado,true);
  response={...base,total_paid_amount:'0.00'};assert.equal((await(await post()).json()).pago_prueba_verificado,false);
  response={...base,transactions:{payments:[]}};assert.equal((await(await post()).json()).pago_prueba_verificado,false);
  response={...base,status:'created'};assert.equal((await(await post()).json()).pago_prueba_verificado,false);
  response={...base,status_detail:'partially_refunded'};assert.equal((await(await post()).json()).pago_prueba_verificado,false);
  response={...base,external_reference:'other'};assert.equal((await post()).status,409);
  console.log('OK: verificación de pago QA por GET, referencia, importe y acreditación, sin efectos secundarios.');
})().catch(e=>{console.error(e);process.exitCode=1});
