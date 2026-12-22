'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const code=fs.readFileSync(path.join(__dirname,'../supabase/functions/hila-formulario-qa/index.ts'),'utf8');
const id='1961de29-845c-448d-8580-c2afb365f198',pid='12345678-1234-4123-8123-123456789abc',token='a'.repeat(64);
const env={SUPABASE_URL:'https://unzkrabfiwbwovsjsbyj.supabase.co',HILA_QA_KEY:'fake-qa-key-for-unit-test-only-123456789',SUPABASE_SERVICE_ROLE_KEY:'fake-db-key'};
let handler,calls=[],completed=false,real=false,badValid=false,badReplay=false;
vm.runInNewContext(code,{Deno:{env:{get:k=>env[k]},serve:h=>handler=h},Response,URL,AbortSignal,TextDecoder,TextEncoder,crypto,fetch:async(url,options)=>{
  const u=new URL(url);assert.equal(u.origin,env.SUPABASE_URL);assert.equal(options.headers.apikey,env.SUPABASE_SERVICE_ROLE_KEY);
  assert(!u.href.includes(token));calls.push(u.pathname);
  const name=u.pathname.split('/').pop();
  if(name==='reservas'){
    assert.equal(options.method,'GET');assert.equal(u.searchParams.get('id'),'eq.'+id);
    return Response.json([{id,es_prueba:!real,estado:'pagada',cantidad:1}]);
  }
  if(name==='participantes'){
    assert.equal(u.searchParams.get('reserva_id'),'eq.'+id);assert.equal(u.searchParams.get('numero'),'eq.1');
    return Response.json([{id:pid,reserva_id:id,numero:1,estado:completed?'completado':'pendiente',private:'never return'}]);
  }
  const body=JSON.parse(options.body);
  if(name==='hila_emitir_acceso_prueba'){
    assert.deepEqual(body,{p_participante_id:pid});return Response.json({ok:true,token});
  }
  assert.deepEqual(body,{p_token:token});
  if(name==='hila_validar_acceso_prueba')
    return Response.json(completed?{valido:badReplay}:{valido:true,participante_id:badValid?id:pid,numero:1});
  if(name==='hila_completar_participante_prueba'){
    if(completed)return Response.json({ok:false});
    completed=true;return Response.json({ok:true,ambiente:'prueba',numero:1,estado:'completado',token_consumido:true});
  }
  throw Error('unexpected call');
}});
const post=(body={intento_id:id,numero:1},key=env.HILA_QA_KEY)=>handler(new Request('https://example.test',{method:'POST',headers:{'Content-Type':'application/json','x-hila-qa-key':key},body:JSON.stringify(body)}));
(async()=>{
  assert.equal((await post(undefined,'wrong')).status,403);
  for(const body of [{intento_id:id,numero:0},{intento_id:id,numero:'1'},{intento_id:id,numero:1,nombre:'PII'},{intento_id:'no',numero:1}])
    assert.equal((await post(body)).status,400);
  assert.equal(calls.length,0);
  real=true;assert.equal((await post()).status,409);assert.equal(calls.length,1);
  real=false;badValid=true;assert.equal((await post()).status,409);assert.equal(completed,false);
  badValid=false;calls=[];
  const result=await post();assert.equal(result.status,200);const good=await result.json();
  assert.equal(good.registro_completado,true);assert.equal(good.token_consumido,true);assert.equal(good.reutilizacion_bloqueada,true);assert.equal(good.formularios_publicos,false);
  for(const secret of [token,env.SUPABASE_SERVICE_ROLE_KEY,'never return',pid])assert(!JSON.stringify(good).includes(secret));
  assert.equal(calls.filter(x=>x.endsWith('hila_completar_participante_prueba')).length,2);
  calls=[];assert.equal((await post()).status,409);assert.equal(calls.length,2);
  completed=false;badReplay=true;assert.equal((await post()).status,502);
  console.log('OK: formulario QA privado, aislamiento, registro, consumo y reutilización bloqueada sin exponer token.');
})().catch(e=>{console.error(e);process.exitCode=1});
