'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path'),{createHmac}=require('node:crypto');
const code=fs.readFileSync(path.join(__dirname,'../supabase/functions/hila-webhook/index.ts'),'utf8');
const orderId='ORDTSTQA123',requestId='qa-request-123';
const env={SUPABASE_URL:'https://unzkrabfiwbwovsjsbyj.supabase.co',MP_TEST_WEBHOOK_SECRET:'fake-webhook-secret-unit-test-only',MP_TEST_ACCESS_TOKEN:'fake-token',SUPABASE_SERVICE_ROLE_KEY:'fake-db-key'};
const base={id:orderId,external_reference:'hila-qa-12345678-1234-4123-8123-123456789abc',country_code:'MEX',currency:'MXN',total_amount:'1000.00',status:'processed',status_detail:'accredited',total_paid_amount:'1000.00',transactions:{payments:[{status:'processed',status_detail:'accredited',amount:'1000.00',paid_amount:'1000.00'}]}};
const intento=base.external_reference.slice('hila-qa-'.length);
let handler,calls=0,dbCalls=0,response=base,upstreamStatus=200,dbStatus=200,logs=[];
let registro={reserva_id:intento,es_prueba:true,estado:'pagada',registro_participantes:1,formularios_habilitados:false,reserva_creada:true,reintento:false};

vm.runInNewContext(code,{Deno:{env:{get:k=>env[k]},serve:h=>handler=h},Response,URL,AbortSignal,TextEncoder,crypto,console:{info:s=>logs.push(s)},fetch:async(url,options)=>{
  if(url===env.SUPABASE_URL+'/rest/v1/rpc/hila_registrar_pago_prueba'){
    dbCalls++;assert.equal(options.method,'POST');assert.equal(options.headers.apikey,env.SUPABASE_SERVICE_ROLE_KEY);
    assert.equal(options.headers.Authorization,'Bearer fake-db-key');
    assert.deepEqual(JSON.parse(options.body),{p_intento_id:intento,p_orden_id:orderId,p_monto_centavos:100000});
    return Response.json(registro,{status:dbStatus});
  }
  calls++;assert.equal(url,'https://api.mercadopago.com/v1/orders/'+orderId);
  assert.equal(options.method,'GET');assert.equal(options.headers.Authorization,'Bearer fake-token');
  return Response.json(response,{status:upstreamStatus});
}});
const post=({id=orderId,signedId=id,ts=String(Date.now()),type='order',invalid=false,omit=false,duplicate=false}={})=>{
  const mac=createHmac('sha256',env.MP_TEST_WEBHOOK_SECRET).update('id:'+signedId+';request-id:'+requestId+';ts:'+ts+';').digest('hex');
  const headers={'x-request-id':requestId};
  if(!omit)headers['x-signature']='ts='+ts+',v1='+(invalid?'0'.repeat(64):mac);
  return handler(new Request('https://example.test/?data.id='+id+'&type='+type+(duplicate?'&data.id=OTHER':''),{
    method:'POST',headers,body:JSON.stringify({data:{id:'SPOOFED'},live_mode:true,total_amount:1})
  }));
};
(async()=>{
  for(const opts of [{invalid:true},{omit:true},{ts:String(Date.now()-600000)},{signedId:'OTHER'},{duplicate:true}])
    assert.equal((await post(opts)).status,401);
  assert.equal(calls,0);
  assert.equal((await(await post({id:'ORDLIVE123'})).json()).ignorada,true);
  assert.equal((await(await post({type:'payment'})).json()).ignorada,true);
  assert.equal(calls,0);
  const good=await(await post()).json();
  assert.equal(good.pago_prueba_verificado,true);assert.equal(good.reserva_creada,true);assert.equal(good.reserva_registrada,true);assert.equal(good.registro_participantes,1);assert.equal(good.formularios_habilitados,false);
  registro={...registro,reserva_creada:false,reintento:true};
  const retry=await(await post({signedId:orderId.toLowerCase(),ts:String(Math.floor(Date.now()/1000))})).json();
  assert.equal(retry.reserva_registrada,true);assert.equal(retry.reserva_creada,false);assert.equal(retry.reintento,true);
  assert.equal(dbCalls,2);
  const financed={...base,total_paid_amount:'1079.10',transactions:{payments:[{...base.transactions.payments[0],paid_amount:'1079.10',payment_method:{type:'credit_card',installments:3}}]}};
  response=financed;assert.equal((await(await post()).json()).reserva_registrada,true);
  for(const fields of [{amount:'999.00'},{paid_amount:'999.00'},{payment_method:{type:'debit_card',installments:3}},{payment_method:{type:'credit_card',installments:1}},{confirmed_amount:'999.00'},{refunds:[{}]},{chargebacks:[{}]}]){
    response={...financed,transactions:{payments:[{...financed.transactions.payments[0],...fields}]}};
    assert.equal((await(await post()).json()).pago_prueba_verificado,false);
  }
  response={...financed,total_paid_amount:'1000.00'};assert.equal((await(await post()).json()).pago_prueba_verificado,false);
  response={...financed,total_paid_amount:undefined};assert.equal((await(await post()).json()).pago_prueba_verificado,false);
  response={...base,status:'created'};assert.equal((await(await post()).json()).pago_prueba_verificado,false);
  response={...base,total_amount:'999.00'};assert.equal((await(await post()).json()).ignorada,true);
  response={...base,external_reference:'other'};assert.equal((await(await post()).json()).ignorada,true);
  response={...base,refunds:[{}]};assert.equal((await(await post()).json()).pago_prueba_verificado,false);
  response={...base,transactions:{payments:[]}};assert.equal((await(await post()).json()).pago_prueba_verificado,false);
  assert.equal(dbCalls,3);
  upstreamStatus=404;assert.equal((await post()).status,502);assert.equal(dbCalls,3);
  upstreamStatus=200;response=base;dbStatus=500;
  assert.equal((await post()).status,502);assert.equal(dbCalls,4);
  dbStatus=200;registro={...registro,es_prueba:false};assert.equal((await post()).status,502);
  assert.equal(dbCalls,5);
  assert(!logs.join('').includes(orderId));assert(!logs.join('').includes(env.MP_TEST_WEBHOOK_SECRET));assert(!logs.join('').includes(intento));assert(!logs.join('').includes(env.SUPABASE_SERVICE_ROLE_KEY));
  console.log('OK: webhook QA firma, ventana, orden, acreditación y ausencia de datos sensibles en logs.');
})().catch(e=>{console.error(e);process.exitCode=1});
