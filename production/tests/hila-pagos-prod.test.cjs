// Mock-only checks; never reaches Mercado Pago or Supabase.
const assert=require('node:assert/strict');
const fs=require('node:fs');
const vm=require('node:vm');
const code=fs.readFileSync(process.argv[2],'utf8');
const id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',res='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',sid='cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const key='x'.repeat(44),orderId='ORD01ABCD',payId='PAY01ABCD',ref='hila-prod-'+id;
const env={SUPABASE_URL:'https://dcuegwerwfqvyfievtcy.supabase.co',HILA_PROD_EDGE_KEY:key,MP_PROD_ACCESS_TOKEN:'APP_USR-'+'x'.repeat(40),SUPABASE_SECRET_KEYS:JSON.stringify({default:'sb_secret_mock'})};
let handler,calls=[],scenario='diag';
let s={ok:true,ambiente:'produccion',intento_id:id,reserva_id:res,orden_id:orderId,referencia_externa:ref,estado:'orden_creada',estado_reserva:'pendiente',total_centavos:2071000,saldo_aplicado_centavos:0,importe_mp_centavos:2071000,cantidad:2,moneda:'MXN',salidas:[sid],correo_comprador:'qa@example.invalid'};
let order={id:orderId,external_reference:ref,currency:'MXN',country_code:'MEX',total_amount:'20710.00',status:'processed',status_detail:'accredited',total_paid_amount:'22348.16',transactions:{payments:[{id:payId,status:'processed',status_detail:'accredited',amount:'20710.00',paid_amount:'22348.16',payment_method:{type:'credit_card',installments:3}}]}};
const response=(data,status=200)=>new Response(JSON.stringify(data),{status});
const fakeFetch=async(url,options)=>{
 calls.push({url,options});
 if(url.endsWith('/users/me'))return response({id:123,site_id:scenario==='wrongcountry'?'MLA':'MLM',tags:[]});
 if(url.endsWith('/hila_consultar_intento_prod'))return response(s);
 if(url.endsWith('/hila_confirmar_pago_prod')){
  const b=JSON.parse(options.body);assert.equal(b.p_pagado_cliente_centavos,2234816);assert.equal(b.p_importe_centavos,2071000);return response({ok:true,estado_reserva:'pagada'});
 }
 if(url.endsWith('/hila_liberar_checkout_prod')){assert.equal(JSON.parse(options.body).p_estado_terminal,'expired');return response({ok:true});}
 if(url.endsWith('/hila_preparar_checkout_prod'))return response({ok:true});
 if(url.endsWith('/hila_asociar_orden_prod'))return response({ok:true});
 if(url.endsWith('/v1/orders')){assert.equal(options.headers['X-Idempotency-Key'],id);return response(order,201);}
 if(url.endsWith('/v1/orders/'+orderId))return response(order);
 throw Error('Unexpected network call '+url);
};
vm.runInNewContext(code,{Deno:{env:{get:k=>env[k]},serve:f=>{handler=f}},TextEncoder,Response,Request,URL,AbortSignal,fetch:fakeFetch,console});
async function req(body,auth=key){calls=[];const r=await handler(new Request('https://example.invalid',{method:'POST',headers:{'x-hila-internal-key':auth},body:JSON.stringify(body)}));return [r.status,await r.json()];}
(async()=>{
 let [status,d]=await req({accion:'diagnostico'},'wrong');assert.equal(status,401);assert.equal(calls.length,0);
 [status,d]=await req({accion:'crear',intento_id:id});assert.equal(status,503);assert.equal(calls.length,0);
 [status,d]=await req({accion:'diagnostico'});assert.equal(status,200);assert.equal(d.mercado_pago_conectado,true);assert.equal(d.cobro_real,false);assert.equal(calls.length,1);assert.ok(!JSON.stringify(d).includes('123'));
 scenario='wrongcountry';[status,d]=await req({accion:'diagnostico'});assert.equal(status,409);
 [status,d]=await req({accion:'verificar',intento_id:id});assert.equal(status,200);assert.equal(d.confirmada,true);assert.equal(calls.length,3);
 order.transactions.payments.push({...order.transactions.payments[0],id:'PAY02XYZ'});[status,d]=await req({accion:'verificar',intento_id:id});assert.equal(d.confirmada,false);assert.equal(calls.length,2);
 order.transactions.payments.pop();order.external_reference='wrong';[status,d]=await req({accion:'verificar',intento_id:id});assert.equal(status,409);assert.equal(calls.length,2);
 order.external_reference=ref;order.transactions.payments[0].payment_method.installments=1;[status,d]=await req({accion:'verificar',intento_id:id});assert.equal(d.confirmada,false);assert.equal(calls.length,2);
 for(const months of [6,9,12,18,24]){order.transactions.payments[0].payment_method.installments=months;[status,d]=await req({accion:'verificar',intento_id:id});assert.equal(d.confirmada,true);assert.equal(calls.length,3);assert.equal(JSON.parse(calls[2].options.body).p_mensualidades,months);}
 order.transactions.payments[0].payment_method.installments=25;[status,d]=await req({accion:'verificar',intento_id:id});assert.equal(d.confirmada,false);assert.equal(calls.length,2);
 order={...order,status:'created',status_detail:'created',total_paid_amount:'0.00',transactions:{payments:[]},checkout_url:'https://www.mercadopago.com.mx/checkout/v1/redirect?order_id='+orderId};
 s={...s,orden_id:null,estado:'preparado'};env.HILA_PROD_ORDERS_READY='true';
 [status,d]=await req({accion:'crear',intento_id:id,salidas:[sid],cantidad:2,total_centavos:2071000,nombre:'Nombre ejemplo',correo:'qa@example.invalid'});assert.equal(status,201);assert.equal(d.checkout_url,order.checkout_url);assert.equal(calls.length,5);
 order.checkout_url='https://example.invalid/checkout/v1/redirect?order_id='+orderId;[status,d]=await req({accion:'crear',intento_id:id,salidas:[sid],cantidad:2,total_centavos:2071000,nombre:'Nombre ejemplo',correo:'qa@example.invalid'});assert.equal(status,502);assert.equal(d.checkout_url,undefined);
 s={...s,orden_id:orderId,estado:'orden_creada'};order={...order,status:'expired',status_detail:'expired',total_paid_amount:'0.00',transactions:{payments:[]}};
 [status,d]=await req({accion:'verificar',intento_id:id});assert.equal(d.estado,'liberado');assert.equal(calls.length,3);
 order.total_paid_amount='1.00';[status,d]=await req({accion:'verificar',intento_id:id});assert.equal(d.confirmada,false);assert.equal(calls.length,2);
 console.log('PASS: 18 mocked checks, no external requests');
})().catch(e=>{console.error(e);process.exitCode=1});

