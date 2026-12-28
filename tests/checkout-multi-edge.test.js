'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const code=fs.readFileSync(path.join(__dirname,'../supabase/functions/hila-crear-checkout-qa/index.ts'),'utf8');
const id='1961de29-845c-448d-8580-c2afb365f198',ord='ORDTST123';
const rows=['vf','col','rap','kay'].map((experiencia_id,i)=>({id:'12345678-1234-4123-8123-123456789ab'+i,experiencia_id,venta_habilitada:false}));
const env={SUPABASE_URL:'https://unzkrabfiwbwovsjsbyj.supabase.co',SUPABASE_SECRET_KEYS:'{"default":"fake-db"}',HILA_QA_KEY:'fake-qa-key-for-unit-test-only-123456789',MP_TEST_ACCESS_TOKEN:'fake-token'};
let handler,calls=[],badQuote=false,noStock=false,badBind=false,badOrder=false,confirmed=false,linked=null,status='created';
vm.runInNewContext(code,{Deno:{env:{get:k=>env[k]},serve:h=>handler=h},URL,Response,AbortSignal,TextDecoder,TextEncoder,crypto,fetch:async(url,options)=>{
  const u=new URL(url);calls.push(u.pathname);
  if(u.pathname==='/rest/v1/rpc/hila_checkout_originales_qa')return Response.json(rows);
  if(['/rest/v1/rpc/hila_preparar_checkout_prueba','/rest/v1/rpc/hila_preparar_checkout_dinamico_qa'].includes(u.pathname)){
    if(noStock)return Response.json({ok:false,ambiente:'prueba',error:'Sin cupo'});
    assert.deepEqual(JSON.parse(options.body),{p_intento_id:id,p_salidas:[rows[0].id,rows[1].id],p_cantidad:2});
    return Response.json({intento_id:id,orden_id:linked,confirmado:confirmed,cotizacion:{moneda:'MXN',cantidad:badQuote?1:2,total_centavos:2071000,descuento_pct:5,reservable:false,
      salidas:rows.slice(0,2).map(s=>({salida_id:s.id,experiencia_id:s.experiencia_id,venta_habilitada:false,cantidad:2}))}});
  }
  if(u.pathname==='/rest/v1/rpc/hila_vincular_checkout_prueba'){
    assert.deepEqual(JSON.parse(options.body),{p_intento_id:id,p_orden_id:ord,p_monto_centavos:2071000});
    return Response.json({ok:!badBind,intento_id:id,orden_id:ord,total_centavos:2071000});
  }
  if(u.pathname==='/v1/orders/'+ord)return Response.json({id:ord,external_reference:'hila-checkout-qa-'+id,currency:'MXN',country_code:'MEX',status,total_amount:'20710.00'});
  assert.equal(u.href,'https://api.mercadopago.com/v1/orders');assert.equal(options.headers['X-Idempotency-Key'],id);
  const body=JSON.parse(options.body);assert.equal(body.total_amount,'20710.00');assert.equal(body.items[0].unit_price,'20710.00');assert.equal(body.items[0].quantity,1);
  assert.equal(body.external_reference,'hila-checkout-qa-'+id);
  return Response.json({id:badOrder?'ORDLIVE123':ord,external_reference:body.external_reference,currency:'MXN',country_code:'MEX',status:'created',total_amount:'20710.00',checkout_url:'https://www.mercadopago.com.mx/checkout/v1/redirect?order_id='+ord,client_token:'never-return'},{status:201});
}});
const body={intento_id:id,experiencias:['vf','col'],cantidad:2};
const post=(b=body,key=env.HILA_QA_KEY)=>handler(new Request('https://example.test',{method:'POST',headers:{'Content-Type':'application/json','x-hila-qa-key':key},body:JSON.stringify(b)}));
(async()=>{
  assert.equal((await post(undefined,'wrong')).status,403);
  for(const b of [{...body,experiencias:['vf','vf']},{...body,precio:1},{...body,cantidad:7},{...body,experiencias:['fake']}])assert.equal((await post(b)).status,400);
  assert.equal(calls.length,0);
  badQuote=true;assert.equal((await post()).status,409);assert(!calls.includes('/v1/orders'));badQuote=false;
  const r=await post();assert.equal(r.status,201);const data=await r.json();
  assert.equal(data.total_mxn,'20710.00');assert.equal(data.cantidad,2);assert.equal(data.experiencias,2);
  assert.equal(data.reserva_creada,false);assert(!JSON.stringify(data).includes('never-return'));
  assert.equal(calls.at(-1),'/rest/v1/rpc/hila_vincular_checkout_prueba');
  badBind=true;const rejected=await post();assert.equal(rejected.status,502);assert(!('checkout_url' in await rejected.json()));badBind=false;
  badOrder=true;assert.equal((await post()).status,502);badOrder=false;
  linked='ORDTSTOTHER';assert.equal((await post()).status,502);linked=ord;
  status='processed';assert.equal((await post()).status,502);status='created';
  confirmed=true;assert.equal((await post()).status,409);confirmed=false;linked=null;
  const dyn={intento_id:id,salidas:[rows[0].id,rows[1].id],cantidad:2};
  calls=[];noStock=true;assert.equal((await post(dyn)).status,409);assert(!calls.includes('/v1/orders'));noStock=false;
  calls=[];const dynResult=await post(dyn);assert.equal(dynResult.status,201);assert(calls.includes('/rest/v1/rpc/hila_preparar_checkout_dinamico_qa'));assert(!calls.includes('/rest/v1/rpc/hila_checkout_originales_qa'));
  assert.equal((await post({...dyn,salidas:[rows[0].id,rows[0].id]})).status,400);
  console.log('OK: checkout múltiple QA, selección, precio persistido, orden y vínculo antes de mostrar checkout.');
})().catch(e=>{console.error(e);process.exitCode=1});
