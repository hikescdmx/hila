'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path'),{createHmac}=require('node:crypto');
const code=fs.readFileSync(path.join(__dirname,'../supabase/functions/hila-webhook/index.ts'),'utf8');
const orderId='ORDTSTQA123',requestId='qa-request-123';
const env={SUPABASE_URL:'https://unzkrabfiwbwovsjsbyj.supabase.co',MP_TEST_WEBHOOK_SECRET:'fake-webhook-secret-unit-test-only',MP_TEST_ACCESS_TOKEN:'fake-token'};
const base={id:orderId,external_reference:'hila-qa-12345678-1234-4123-8123-123456789abc',country_code:'MEX',currency:'MXN',total_amount:'1000.00',status:'processed',status_detail:'accredited',total_paid_amount:'1000.00',transactions:{payments:[{status:'processed',status_detail:'accredited',paid_amount:'1000.00'}]}};
let handler,calls=0,response=base,upstreamStatus=200,logs=[];
vm.runInNewContext(code,{Deno:{env:{get:k=>env[k]},serve:h=>handler=h},Response,URL,AbortSignal,TextEncoder,crypto,console:{info:s=>logs.push(s)},fetch:async(url,options)=>{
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
  assert.equal(good.pago_prueba_verificado,true);assert.equal(good.reserva_creada,false);assert.equal(good.formularios_habilitados,false);
  assert.equal((await(await post({signedId:orderId.toLowerCase(),ts:String(Math.floor(Date.now()/1000))})).json()).pago_prueba_verificado,true);
  response={...base,status:'created'};assert.equal((await(await post()).json()).pago_prueba_verificado,false);
  response={...base,total_amount:'999.00'};assert.equal((await(await post()).json()).ignorada,true);
  response={...base,external_reference:'other'};assert.equal((await(await post()).json()).ignorada,true);
  response={...base,refunds:[{}]};assert.equal((await(await post()).json()).pago_prueba_verificado,false);
  response={...base,transactions:{payments:[]}};assert.equal((await(await post()).json()).pago_prueba_verificado,false);
  upstreamStatus=404;assert.equal((await post()).status,502);
  assert(!logs.join('').includes(orderId));assert(!logs.join('').includes(env.MP_TEST_WEBHOOK_SECRET));
  console.log('OK: webhook QA firma, ventana, orden, acreditación y ausencia de datos sensibles en logs.');
})().catch(e=>{console.error(e);process.exitCode=1});
