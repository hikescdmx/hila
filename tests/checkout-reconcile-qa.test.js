'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const code=fs.readFileSync(path.join(__dirname,'../supabase/functions/hila-verificar-checkout-qa/index.ts'),'utf8');
const id='1961de29-845c-448d-8580-c2afb365f198',orderId='ORDTSTQA123';
const env={SUPABASE_URL:'https://unzkrabfiwbwovsjsbyj.supabase.co',HILA_QA_KEY:'fake-manual-test-'.repeat(3),HILA_CHECKOUT_RECONCILIACION_KEY:'fake-auto-test-'.repeat(3),HILA_CORREOS_AUTO_KEY:'fake-mail-test-'.repeat(3),MP_TEST_ACCESS_TOKEN:'fake-token',SUPABASE_SERVICE_ROLE_KEY:'fake-db-key'};
const base={id:orderId,external_reference:'hila-checkout-qa-'+id,country_code:'MEX',currency:'MXN',total_amount:'1000.00',status:'created',total_paid_amount:'0.00',transactions:{payments:[]}};
const paid={...base,status:'processed',status_detail:'accredited',total_paid_amount:'1000.00',transactions:{payments:[{status:'processed',status_detail:'accredited',amount:'1000.00',paid_amount:'1000.00',payment_method:{type:'credit_card',installments:1}}]}};
let handler,state,after,cancelable,none,released,confirmed,cancel,release,confirm,gets,bound;
const reset=(o=base,next=null,eligible=true)=>{state=o;after=next;cancelable=eligible;none=false;released=false;confirmed=false;cancel=0;release=0;confirm=0;gets=0;bound=orderId;};
vm.runInNewContext(code,{Deno:{env:{get:k=>env[k]},serve:h=>handler=h},Response,AbortSignal,TextDecoder,TextEncoder,crypto,fetch:async(url,o)=>{
 if(url.endsWith('/hila_checkout_reconciliar_tomar_qa'))return Response.json({ok:true,ambiente:'prueba',...(none?{sin_pendientes:true}:{intento_id:id,cancelable})});
 if(url.endsWith('/hila_consultar_checkout_prueba'))return Response.json({ok:true,intento_id:id,orden_id:bound,confirmado:confirmed,dinamico:true,liberado:released,cotizacion:{total_centavos:100000,cantidad:1,moneda:'MXN',reservable:false}});
 if(url.endsWith('/hila_liberar_checkout_dinamico_qa')){assert.equal(JSON.parse(o.body).p_estado,state.status);assert(['canceled','expired'].includes(state.status));release++;released=true;return Response.json({ok:true,liberado:true});}
 if(url.endsWith('/hila_confirmar_checkout_prueba')){confirm++;confirmed=true;return Response.json({reserva_id:id,es_prueba:true,estado:'pagada',registro_participantes:1,formularios_habilitados:false,reserva_creada:true,reintento:false});}
 if(url.endsWith('/cancel')){assert.equal(o.method,'POST');assert.equal(o.headers['X-Idempotency-Key'],'hila-qa-cancel-'+id);cancel++;if(after)state=after;return new Response('',{status:after?200:409});}
 assert.equal(url,'https://api.mercadopago.com/v1/orders/'+orderId);assert.equal(o.method,'GET');gets++;return Response.json(state);
}});
const post=(body={accion:'conciliar'},key='auto')=>handler(new Request('https://example.test',{method:'POST',headers:{'Content-Type':'application/json',...(key==='auto'?{'x-hila-checkout-reconciliacion-key':env.HILA_CHECKOUT_RECONCILIACION_KEY}:key==='manual'?{'x-hila-qa-key':env.HILA_QA_KEY}:{})},body:JSON.stringify(body)}));
(async()=>{
 reset();assert.equal((await post(undefined,'none')).status,403);assert.equal((await post(undefined,'manual')).status,403);assert.equal((await post({accion:'conciliar',intento_id:id})).status,403);assert.equal((await post({intento_id:id})).status,400);
 none=true;assert.equal((await(await post()).json()).sin_pendientes,true);assert.equal(gets,0);
 reset(base,null,false);assert.equal((await(await post()).json()).liberada,false);assert.equal(cancel,0);
 reset(base,{...base,status:'canceled'});assert.equal((await(await post()).json()).liberada,true);assert.equal(cancel,1);assert.equal(gets,2);assert.equal(release,1);
 reset(base,null);assert.equal((await(await post()).json()).liberada,false);assert.equal(cancel,1);assert.equal(release,0);
 reset(base,paid);assert.equal((await(await post()).json()).confirmada,true);assert.equal(cancel,1);assert.equal(confirm,1);assert.equal(release,0);
 reset(paid);assert.equal((await(await post()).json()).confirmada,true);assert.equal(cancel,0);assert.equal(confirm,1);
 for(const o of [{...base,status:'processing'},{...base,status:'action_required',transactions:{payments:[{status:'pending'}]}},{...base,total_paid_amount:'1.00'},{...base,status:'canceled',total_paid_amount:'1.00'},{...base,chargebacks:[{}]}]){
  reset(o);assert.equal((await(await post()).json()).liberada,false);assert.equal(cancel,0);assert.equal(release,0);
 }
 reset({...base,status:'expired'});assert.equal((await(await post()).json()).liberada,true);assert.equal(cancel,0);assert.equal(release,1);
 reset({...base,total_amount:'999.99'});assert.equal((await post()).status,409);assert.equal(cancel,0);assert.equal(release,0);
 reset();bound=null;assert.equal((await post()).status,409);assert.equal(gets,0);assert.equal(release,0);
 reset();released=true;assert.equal((await(await post()).json()).sin_pendientes,true);assert.equal(gets,0);
 console.log('OK: reconciliación QA, autorización dedicada, ventana, cancelación releída, carrera con pago, órdenes inciertas y sin orden no liberadas.');
})().catch(e=>{console.error(e);process.exitCode=1});
