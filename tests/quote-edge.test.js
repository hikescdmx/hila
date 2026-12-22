'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const code=fs.readFileSync(path.join(__dirname,'../supabase/functions/hila-cotizar/index.ts'),'utf8');
const env={SUPABASE_URL:'https://example.test',SUPABASE_SECRET_KEYS:'{"default":"test-secret"}'};
let handler,calls=0;
vm.runInNewContext(code,{Deno:{env:{get:k=>env[k]},serve:h=>{handler=h}},URL,Response,AbortSignal,TextDecoder,fetch:async(url,options)=>{
  calls++;
  assert.equal(options.headers.apikey,'test-secret');
  if(url.pathname==='/rest/v1/salidas'){
    assert.equal(options.method,'GET');
    return Response.json([{id:'id1',experiencia_id:'vf'},{id:'id2',experiencia_id:'col'}]);
  }
  assert.equal(url.pathname,'/rest/v1/rpc/hila_cotizar');
  assert.deepEqual(JSON.parse(options.body),{p_salidas:['id1','id2'],p_cantidad:2});
  return Response.json({cantidad:2,moneda:'MXN',subtotal_centavos:2180000,descuento_pct:5,descuento_centavos:109000,total_centavos:2071000,reservable:false,salidas:[],privado:'no exponer'});
}});
const post=body=>handler(new Request('https://example.test',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)}));
(async()=>{
  assert.equal((await handler(new Request('https://example.test'))).status,405);
  for(const bad of [{experiencias:['vf','vf'],cantidad:2},{experiencias:['vf'],cantidad:7},{experiencias:['vf'],cantidad:2,precio:1},{experiencias:['x'],cantidad:2}]) assert.equal((await post(bad)).status,400);
  assert.equal(calls,0);
  const r=await post({experiencias:['vf','col'],cantidad:2});
  assert.equal(r.status,200);
  const c=await r.json();assert.equal(c.cotizacion.total_mxn,'20710.00');assert.equal(c.cotizacion.reservable,false);assert(!JSON.stringify(c).includes('no exponer'));
  assert.equal(calls,2);
  console.log('OK: cotizador de lectura, selección, cantidades, rechazo de importes externos, resultado del servidor.');
})().catch(e=>{console.error(e);process.exitCode=1});
