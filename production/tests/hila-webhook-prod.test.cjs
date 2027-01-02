const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict'),{createHmac,webcrypto}=require('node:crypto');
const code=fs.readFileSync(process.argv[2],'utf8');
let handler,calls=[],logs=[];
const secret='s'.repeat(40),id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',orderId='ORDABC123',ref='hila-prod-'+id;
let snapshot={ok:true,ambiente:'produccion',intento_id:id,moneda:'MXN',total_centavos:2071000,saldo_aplicado_centavos:0,importe_mp_centavos:2071000,referencia_externa:ref,orden_id:orderId};
let order={id:orderId,external_reference:ref,currency:'MXN',country_code:'MEX',total_amount:'20710.00',status:'processed',status_detail:'accredited',total_paid_amount:'22348.16',transactions:{payments:[{id:'PAYABC123',status:'processed',status_detail:'accredited',amount:'20710.00',paid_amount:'22348.16',payment_method:{type:'credit_card',installments:3}}]}};
const env={SUPABASE_URL:'https://dcuegwerwfqvyfievtcy.supabase.co',MP_PROD_WEBHOOK_SECRET:secret,MP_PROD_ACCESS_TOKEN:'APP_USR-'+'x'.repeat(40),SUPABASE_SECRET_KEYS:JSON.stringify({default:'sb_secret_mock'})};
const response=x=>new Response(JSON.stringify(x),{status:200});
const fakeFetch=async(url,options)=>{
 calls.push({url,options});
 if(url.endsWith('/v1/orders/'+orderId))return response(order);
 if(url.endsWith('/hila_consultar_intento_prod'))return response(snapshot);
 if(url.endsWith('/hila_liberar_checkout_prod')){assert.equal(JSON.parse(options.body).p_estado_terminal,'expired');return response({ok:true,reintento:false});}
 if(url.endsWith('/hila_asociar_orden_prod'))return response({ok:true});
 if(url.endsWith('/hila_saldo_confirmar_pago_prod')){const b=JSON.parse(options.body);assert.equal(b.p_importe_centavos,400000);assert.equal(b.p_pagado_cliente_centavos,430000);return response({ok:true,estado_reserva:'pagada',reintento:false});}
 if(url.endsWith('/hila_saldo_asociar_orden_prod')){assert.equal(JSON.parse(options.body).p_monto_centavos,400000);return response({ok:true});}
 if(url.endsWith('/hila_saldo_liberar_checkout_prod')){assert.equal(JSON.parse(options.body).p_monto_centavos,400000);return response({ok:true});}
 if(url.endsWith('/hila_confirmar_pago_prod')){const b=JSON.parse(options.body);assert.equal(b.p_pagado_cliente_centavos,2234816);assert.equal(b.p_importe_centavos,2071000);return response({ok:true,estado_reserva:'pagada',reintento:true});}
 throw Error('Unexpected');
};
vm.runInNewContext(code,{Deno:{env:{get:k=>env[k]},serve:f=>{handler=f}},TextEncoder,Response,Request,URL,AbortSignal,crypto:webcrypto,fetch:fakeFetch,console:{info:x=>logs.push(x)},Uint8Array});
async function req({id=orderId,type='order',valid=true,offset=0,body={}}={}){
 calls=[];const requestId='req-1',ts=String(Date.now()+offset);
 const sig=createHmac('sha256',valid?secret:'wrong').update('id:'+id.toLowerCase()+';request-id:'+requestId+';ts:'+ts+';').digest('hex');
 const r=await handler(new Request('https://example.invalid?data.id='+id+'&type='+type,{method:'POST',headers:{'x-signature':'ts='+ts+',v1='+sig,'x-request-id':requestId},body:JSON.stringify(body)}));
 return [r.status,await r.json()];
}
(async()=>{
 let [status,d]=await req({valid:false});assert.equal(status,401);assert.equal(calls.length,0);
 [status,d]=await req({offset:-600000});assert.equal(status,401);assert.equal(calls.length,0);
 [status,d]=await req({id:'ORDTST123'});assert.equal(status,200);assert.equal(d.ignorada,true);assert.equal(calls.length,0);
 [status,d]=await req({type:'payment'});assert.equal(status,200);assert.equal(calls.length,0);
 [status,d]=await req({body:{status:'failed',total_amount:'1'}});assert.equal(status,200);assert.equal(d.confirmada,true);assert.equal(calls.length,3);
 for(const months of [6,9,12,18,24]){order.transactions.payments[0].payment_method.installments=months;[status,d]=await req();assert.equal(status,200);assert.equal(d.confirmada,true);assert.equal(JSON.parse(calls[2].options.body).p_mensualidades,months);}
 order.transactions.payments[0].payment_method.installments=25;[status,d]=await req();assert.equal(status,409);assert.equal(calls.length,2);
 order.transactions.payments[0].payment_method.installments=3;
 snapshot.orden_id=null;[status,d]=await req();assert.equal(status,200);assert.equal(d.confirmada,true);assert.equal(calls.length,4);assert.ok(calls[2].url.endsWith('/hila_asociar_orden_prod'));
 snapshot.orden_id=orderId;order.transactions.payments.push({...order.transactions.payments[0],id:'PAYXYZ'});[status,d]=await req();assert.equal(status,409);assert.equal(calls.length,2);
 order.transactions.payments.pop();order.status='canceled';[status,d]=await req();assert.equal(status,200);assert.equal(d.requiere_revision,true);assert.equal(calls.length,2);
 order.status='processed';order.external_reference='unrelated';[status,d]=await req();assert.equal(status,200);assert.equal(d.ignorada,true);assert.equal(calls.length,1);
 order.external_reference=ref;order.status='expired';order.total_paid_amount='0.00';order.transactions={payments:[]};[status,d]=await req();assert.equal(status,200);assert.equal(d.liberada,true);assert.equal(calls.length,3);
 order.transactions={payments:[{status:'processing',paid_amount:'0.00'}]};[status,d]=await req();assert.equal(d.requiere_revision,true);assert.equal(calls.length,2);
 snapshot={...snapshot,orden_id:null,total_centavos:580000,importe_mp_centavos:400000,saldo_aplicado_centavos:180000};
 order={...order,status:'processed',status_detail:'accredited',total_amount:'4000.00',total_paid_amount:'4300.00',transactions:{payments:[{id:'PAYABC123',status:'processed',status_detail:'accredited',amount:'4000.00',paid_amount:'4300.00',payment_method:{type:'credit_card',installments:24}}]}};
 [status,d]=await req();assert.equal(d.confirmada,true);assert.ok(calls[2].url.endsWith('/hila_saldo_asociar_orden_prod'));assert.ok(calls[3].url.endsWith('/hila_saldo_confirmar_pago_prod'));
 snapshot.orden_id=orderId;order.total_amount='5800.00';[status,d]=await req();assert.equal(status,409);assert.equal(calls.length,2);
 order.total_amount='4000.00';order.status='expired';order.total_paid_amount='0.00';order.transactions={payments:[]};[status,d]=await req();assert.equal(d.liberada,true);assert.ok(calls[2].url.endsWith('/hila_saldo_liberar_checkout_prod'));
 assert.ok(!logs.join('').includes(secret));console.log('PASS: 20 signed webhook scenarios with mock API, no external network');
})().catch(e=>{console.error(e);process.exitCode=1});

