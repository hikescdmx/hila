// Mock only: every fetch is intercepted; no actual order, payment or database.
const assert=require('node:assert/strict');
const fs=require('node:fs');
const vm=require('node:vm');
const path=require('node:path');
const code=fs.readFileSync(path.join(__dirname,'../supabase/functions/hila-pagos-prod/index.ts'),'utf8');
const id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',res='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',sid='cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const key='x'.repeat(44),orderId='ORDREGABC',payId='PAYREGABC',ref='hila-prod-'+id;
const env={SUPABASE_URL:'https://dcuegwerwfqvyfievtcy.supabase.co',HILA_PROD_EDGE_KEY:key,MP_PROD_ACCESS_TOKEN:'APP_USR-'+'x'.repeat(40),SUPABASE_SECRET_KEYS:JSON.stringify({default:'sb_secret_mock'}),HILA_PROD_ORDERS_READY:'true',HILA_PROD_SALDO_READY:'true'};
let handler,calls=[],s,order;
const response=(data,status=200)=>new Response(JSON.stringify(data),{status});
const fakeFetch=async(url,options)=>{
 const b=options.body?JSON.parse(options.body):null;calls.push({url,b});
 if(url.endsWith('/hila_consultar_intento_prod'))return response(s);
 if(url.endsWith('/hila_saldo_cotizar_prod'))return response({ok:true,ambiente:"produccion",total_centavos:580000,importe_mp_centavos:400000,saldo_aplicado_centavos:180000});
 if(url.endsWith('/hila_saldo_confirmar_total_prod')){assert.equal(s.importe_mp_centavos,0);return response({ok:true,estado_reserva:'pagada'});}
 if(url.endsWith('/hila_saldo_preparar_checkout_prod')){assert.equal(b.p_saldo_esperado,s.saldo_aplicado_centavos);assert.equal(b.p_total_esperado,s.total_centavos);return response({ok:true});}
 if(url.endsWith('/hila_preparar_checkout_prod'))return response({ok:true});
 if(/hila_(?:saldo_)?(?:asociar_orden|confirmar_pago|liberar_checkout)_prod$/.test(url)){
  assert.equal(url.includes('hila_saldo_'),s.saldo_aplicado_centavos>0);
  assert.equal(b.p_importe_centavos??b.p_monto_centavos,s.importe_mp_centavos);
  return response({ok:true,estado_reserva:'pagada'});
 }
 if(url.endsWith('/v1/orders')){assert.equal(b.total_amount,(s.importe_mp_centavos/100).toFixed(2));assert.equal(options.headers['X-Idempotency-Key'],id);return response(order,201);}
 if(url.endsWith('/v1/orders/'+orderId))return response(order);
 throw Error('Unexpected network call '+url);
};
vm.runInNewContext(code,{Deno:{env:{get:k=>env[k]},serve:f=>{handler=f}},TextEncoder,Response,Request,URL,AbortSignal,fetch:fakeFetch,console});
async function req(body,auth=key){calls=[];const r=await handler(new Request('https://example.invalid',{method:'POST',headers:{'x-hila-internal-key':auth},body:JSON.stringify(body)}));return [r.status,await r.json()];}
function set(credit){
 s={ok:true,ambiente:'produccion',intento_id:id,reserva_id:res,orden_id:null,referencia_externa:ref,estado:'preparado',estado_reserva:'pendiente',total_centavos:580000,saldo_aplicado_centavos:credit,importe_mp_centavos:580000-credit,cantidad:1,moneda:'MXN',salidas:[sid],correo_comprador:'qa@example.invalid'};
 order={id:orderId,external_reference:ref,currency:'MXN',country_code:'MEX',total_amount:(s.importe_mp_centavos/100).toFixed(2),status:'created',status_detail:'created',total_paid_amount:'0.00',transactions:{payments:[]},checkout_url:'https://www.mercadopago.com.mx/checkout/v1/redirect?order_id='+orderId};
}
const create=()=>({accion:'crear',intento_id:id,salidas:[sid],cantidad:1,total_centavos:580000,nombre:'Regresion',correo:'qa@example.invalid',...(s.saldo_aplicado_centavos?{codigo:'a'.repeat(64),saldo_centavos:s.saldo_aplicado_centavos}:{})});
(async()=>{
 set(0);let [status,d]=await req(create());assert.equal(status,201);assert.equal(d.importe_mp_centavos,580000);
 set(180000);[status,d]=await req(create());assert.equal(status,201);assert.equal(d.importe_mp_centavos,400000);
 set(580000);[status,d]=await req(create());assert.equal(status,200);assert.equal(d.estado,'confirmado');assert(!calls.some(c=>c.url.includes('api.mercadopago.com')));
 [status,d]=await req({accion:'verificar',intento_id:id});assert.equal(d.confirmada,true);assert(!calls.some(c=>c.url.includes('api.mercadopago.com')));
 s={...s,estado:'confirmado',estado_reserva:'pagada',orden_id:'SALDO-'+id};
 [status,d]=await req({accion:'verificar',intento_id:id});assert.equal(d.fuente,'saldo');assert.equal(calls.length,1);
 set(180000);s.orden_id=orderId;s.estado='orden_creada';order.status='processed';order.status_detail='accredited';order.total_paid_amount='4300.00';
 order.transactions.payments=[{id:payId,status:'processed',status_detail:'accredited',amount:'4000.00',paid_amount:'4300.00',payment_method:{type:'credit_card',installments:24}}];
 [status,d]=await req({accion:'verificar',intento_id:id});assert.equal(d.confirmada,true);assert.equal(d.fuente,'mixto');assert.equal(calls[2].b.p_mensualidades,24);
 order.total_amount='5800.00';[status,d]=await req({accion:'verificar',intento_id:id});assert.equal(status,409);assert.equal(calls.length,2);
 set(180000);s.orden_id=orderId;s.estado='orden_creada';order.status='expired';order.status_detail='expired';
 [status,d]=await req({accion:'verificar',intento_id:id});assert.equal(d.estado,'liberado');
 env.HILA_PROD_SALDO_READY='false';set(180000);[status,d]=await req(create());assert.equal(status,409);assert.equal(calls.length,0);
 env.HILA_PROD_SALDO_READY='true';[status,d]=await req({accion:'cotizar_saldo',salidas:[sid],cantidad:1,correo:'qa@example.invalid',codigo:'a'.repeat(64)},'wrong');assert.equal(status,401);assert.equal(calls.length,0);
 console.log('PASS: 10 checkout mock scenarios, no external calls');
})().catch(e=>{console.error(e);process.exitCode=1});
