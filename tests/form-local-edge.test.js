'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const code=fs.readFileSync(path.join(__dirname,'../supabase/functions/hila-formulario-local-qa/index.ts'),'utf8');
const token='a'.repeat(64),pid='12345678-1234-4123-8123-123456789abc',origin='http://127.0.0.1:5500';
const env={SUPABASE_URL:'https://unzkrabfiwbwovsjsbyj.supabase.co',HILA_LOCAL_QA_ENABLED:'true',SUPABASE_SERVICE_ROLE_KEY:'fake-db-key'};
let handler,calls=0,completed=false;
vm.runInNewContext(code,{Deno:{env:{get:k=>env[k]},serve:h=>handler=h},Response,AbortSignal,TextDecoder,TextEncoder,fetch:async(url,options)=>{
  calls++;assert(!url.includes(token));assert.equal(options.headers.apikey,env.SUPABASE_SERVICE_ROLE_KEY);
  const {p_token}=JSON.parse(options.body);assert.equal(options.method,'POST');
  if(url.endsWith('/hila_validar_acceso_prueba'))return Response.json(p_token===token&&!completed?{valido:true,participante_id:pid,numero:1}:{valido:false});
  if(url.endsWith('/hila_completar_participante_prueba')){
    if(p_token!==token||completed)return Response.json({ok:false});
    completed=true;return Response.json({ok:true,ambiente:'prueba',numero:1,estado:'completado',token_consumido:true});
  }
  throw Error('unexpected rpc');
}});
const post=(body={accion:'validar',token},from=origin)=>handler(new Request('https://example.test',{method:'POST',headers:{'Content-Type':'application/json',Origin:from},body:JSON.stringify(body)}));
(async()=>{
  const pre=await handler(new Request('https://example.test',{method:'OPTIONS',headers:{Origin:origin}}));assert.equal(pre.status,204);assert.equal(pre.headers.get('Access-Control-Allow-Origin'),origin);
  assert.equal((await post(undefined,'null')).status,403);
  assert.equal((await post(undefined,'https://example.org')).status,403);
  env.HILA_LOCAL_QA_ENABLED='false';assert.equal((await post()).status,503);env.HILA_LOCAL_QA_ENABLED='true';
  for(const body of [{accion:'emitir',token},{accion:'validar',token:'invalid'},{accion:'completar',token,nombre:'PII'}])assert.equal((await post(body)).status,400);
  assert.equal(calls,0);
  assert.equal((await post({accion:'completar',token:'b'.repeat(64)})).status,403);
  const valid=await(await post()).json();assert.deepEqual(valid,{ok:true,ambiente:'prueba',numero:1,datos_ficticios:true});
  const result=await post({accion:'completar',token});assert.equal(result.status,200);
  assert.equal(result.headers.get('Cache-Control'),'no-store');const good=await result.json();assert.equal(good.registro_completado,true);
  for(const secret of [token,env.SUPABASE_SERVICE_ROLE_KEY,pid])assert(!JSON.stringify(good).includes(secret));
  assert.equal((await post()).status,403);assert.equal((await post({accion:'completar',token})).status,403);
  const html=fs.readFileSync(path.join(__dirname,'../registro-qa.html'),'utf8');
  const js=fs.readFileSync(path.join(__dirname,'../hila-registro-qa.js'),'utf8');
  assert(html.includes('Content-Security-Policy')&&html.includes('type="password"'));
  for(const forbidden of ['HILA_QA_KEY','SERVICE_ROLE','localStorage','sessionStorage','console.log'])assert(!js.includes(forbidden));
  console.log('OK: QA local, CORS exacto, token de participante, no PII, sin administración ni emisión pública.');
})().catch(e=>{console.error(e);process.exitCode=1});
