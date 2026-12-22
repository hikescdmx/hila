'use strict';
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const path = require('node:path');
const code = fs.readFileSync(path.join(__dirname,'../supabase/functions/hila-catalogo/index.ts'),'utf8');
function boot(env, upstream) {
  let handler;
  vm.runInNewContext(code,{Deno:{env:{get:k=>env[k]},serve:h=>{handler=h;}},URL,Response,AbortSignal,fetch:upstream});
  return handler;
}
(async () => {
  const env={SUPABASE_URL:'https://example.test',SUPABASE_SECRET_KEYS:'{"default":"fake-secret"}'};
  let calls=0;
  const fn=boot(env,async (url,options)=>{
    calls++;
    assert.equal(url.pathname,'/rest/v1/salidas');
    assert.equal(options.method,'GET');
    assert.equal(options.headers.apikey,'fake-secret');
    assert.equal(options.headers.Authorization,undefined);
    return new Response(JSON.stringify([{id:'test-id',experiencia_id:'vf',fecha_salida:'2027-04-02',fecha_regreso:'2027-04-03',capacidad:20,venta_habilitada:false,experiencias:{nombre:'Vía Ferrata',ubicacion:'Hidalgo',pagina:'via-ferrata.html',precio_centavos:580000,moneda:'MXN',privado:'NO DEVOLVER'}}]));
  });
  const rejected=await fn({method:'POST'});
  assert.equal(rejected.status,405);assert.equal(calls,0);
  const response=await fn({method:'GET'});
  assert.equal(response.status,200);
  const data=await response.json();
  assert.equal(data.experiencias[0].precio_mxn,'5800.00');
  assert.equal(data.experiencias[0].venta_habilitada,false);
  assert(!JSON.stringify(data).includes('NO DEVOLVER'));
  const offline=boot(env,async()=>new Response('secret-provider-details',{status:403}));
  const failure=await offline({method:'GET'});
  assert.equal(failure.status,502);assert(!(await failure.text()).includes('secret-provider-details'));
  const missing=boot({},async()=>{throw Error('No debe llamar a fetch');});
  assert.equal((await missing({method:'GET'})).status,503);
  console.log('OK: catálogo, importes, método, salida protegida y errores.');
})().catch(e=>{console.error(e);process.exit(1);});
