'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const code=fs.readFileSync(path.join(__dirname,'../supabase/functions/hila-crear-pago/index.ts'),'utf8');
const id='1961de29-845c-448d-8580-c2afb365f198';
const env={SUPABASE_URL:'https://unzkrabfiwbwovsjsbyj.supabase.co',SUPABASE_SECRET_KEYS:'{"default":"fake-db"}',HILA_QA_KEY:'fake-qa-key-for-unit-test-only-123456789',MP_TEST_ACCESS_TOKEN:'fake-token'};
let handler, calls=[], sales=false, badPrice=false, live=false, badUrl=false, mpStatus=201, missingPaid=false, currentStatus="created", currentDetail="created", currentPaid, currentPayments, lookupStatus=200;
vm.runInNewContext(code,{Deno:{env:{get:k=>env[k]},serve:h=>handler=h},URL,Response,AbortSignal,TextDecoder,TextEncoder,crypto,fetch:async(url,options)=>{
  const u=new URL(url);calls.push(u.pathname);
  if(u.pathname==='/rest/v1/salidas'){
    assert.equal(options.headers.apikey,'fake-db');
    return Response.json(['vf','col','rap','kay'].map(experiencia_id=>({id:experiencia_id,experiencia_id,venta_habilitada:sales})));
  }
  if(u.pathname==='/rest/v1/rpc/hila_cotizar'){
    assert.deepEqual(JSON.parse(options.body),{p_salidas:['kay'],p_cantidad:1});
    return Response.json({moneda:'MXN',cantidad:1,total_centavos:badPrice?1:100000,reservable:false,salidas:[{experiencia_id:'kay',venta_habilitada:false}]});
  }
  if(u.pathname==='/v1/orders/ORDTST123'){
    assert.equal(options.method,'GET');assert.equal(options.headers.Authorization,'Bearer fake-token');
    return Response.json({id:'ORDTST123',external_reference:'hila-qa-'+id,currency:'MXN',country_code:'MEX',
      status:currentStatus,status_detail:currentDetail,total_amount:'1000.00',
      total_paid_amount:currentPaid,transactions:currentPayments===undefined?undefined:{payments:currentPayments}}, {status:lookupStatus});
  }
  assert.equal(u.href,'https://api.mercadopago.com/v1/orders');
  assert.equal(options.headers.Authorization,'Bearer fake-token');
  assert.equal(options.headers['X-Idempotency-Key'],id);
  const body=JSON.parse(options.body);
  assert.equal(body.total_amount,'1000.00');assert.equal(body.processing_mode,'manual');
  assert.equal(body.items[0].unit_price,'1000.00');assert.equal(body.items[0].quantity,1);
  const order=live?'ORDLIVE123':'ORDTST123';
  return Response.json({id:order,external_reference:body.external_reference,currency:'MXN',country_code:'MEX',status:'created',total_amount:'1000.00',total_paid_amount:missingPaid?undefined:'0.00',checkout_url:`https://${badUrl?'evil.example':'www.mercadopago.com.mx'}/checkout/v1/redirect?order_id=${order}`,client_token:'never-return'}, {status:mpStatus});
}});
const post=(body={intento_id:id},key=env.HILA_QA_KEY)=>handler(new Request('https://example.test',{method:'POST',headers:{'Content-Type':'application/json','x-hila-qa-key':key},body:JSON.stringify(body)}));
(async()=>{
  assert.equal((await handler(new Request('https://example.test'))).status,405);
  assert.equal((await post(undefined,'wrong')).status,403);
  assert.equal((await post({intento_id:id,precio:1})).status,400);
  assert.equal((await post({intento_id:'bad'})).status,400);
  assert.equal(calls.length,0);
  sales=true;assert.equal((await post()).status,409);sales=false;
  badPrice=true;assert.equal((await post()).status,409);badPrice=false;
  assert(!calls.includes('/v1/orders'));
  const r=await post();assert.equal(r.status,201);const result=await r.json();
  assert.equal(result.total_mxn,'1000.00');assert.equal(result.reserva_creada,false);
  assert.equal(result.pago_confirmado,false);assert(!JSON.stringify(result).includes('never-return'));
  assert.equal((await post()).status,201); // idempotency key checked in mock on every call
  live=true;const blocked=await post();assert.equal(blocked.status,502);
  const diag=await blocked.json();assert.equal(diag.diagnostico.id_de_prueba,false);
  assert.equal(diag.diagnostico.importe_coincide,true);assert(!JSON.stringify(diag).includes('ORDLIVE123'));live=false;
  missingPaid=true;const missing=await post();assert.equal(missing.status,201);
  const confirmed=await missing.json();assert.equal(confirmed.estado_verificado,true);assert.equal(confirmed.pago_confirmado,false);
  currentPaid='1000.00';assert.equal((await post()).status,502);currentPaid=undefined;
  currentPayments=[{status:'processed',paid_amount:'1000.00'}];assert.equal((await post()).status,502);currentPayments=[];
  currentStatus='processed';assert.equal((await post()).status,502);currentStatus='created';
  currentDetail='accredited';const contradictory=await post();assert.equal(contradictory.status,502);
  const diagDetail=await contradictory.json();assert.equal(diagDetail.diagnostico.estado_created,true);assert.equal(diagDetail.diagnostico.detalle_compatible,false);
  currentDetail=undefined;assert.equal((await post()).status,201);
  currentDetail='';assert.equal((await post()).status,201);
  currentDetail='unknown';assert.equal((await post()).status,502);
  currentDetail='created';
  lookupStatus=404;assert.equal((await post()).status,502);lookupStatus=200;
  missingPaid=false;currentPaid='0.00';assert.equal((await post()).status,201);
  badUrl=true;assert.equal((await post()).status,502);badUrl=false;
  mpStatus=401;assert.equal((await post()).status,502);
  console.log('OK: orden QA, acceso privado, importe servidor, idempotencia solicitada, ventas cerradas, entorno y URL validados.');
})().catch(e=>{console.error(e);process.exitCode=1});
