// Simulated provider, SQL, and Resend. No external request.
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict'),{webcrypto,createHmac,createHash}=require('node:crypto');
const code=fs.readFileSync(require('node:path').join(__dirname,'../supabase/functions/hila-reembolsos-prod/index.ts'),'utf8');
const id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',attempt='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',ref='hila-prod-'+attempt,key='x'.repeat(44);
const env={SUPABASE_URL:'https://dcuegwerwfqvyfievtcy.supabase.co',HILA_PROD_EDGE_KEY:key,MP_PROD_ACCESS_TOKEN:'APP_USR-'+'x'.repeat(40),SUPABASE_SECRET_KEYS:JSON.stringify({default:'sb_secret_mock'}),HILA_PROD_REFUNDS_READY:'true',HILA_PROD_SALDO_READY:'true',RESEND_PROD_API_KEY:'re_mock_key_12345',HILA_PROD_EMAILS_READY:'true'};
const expectedCode=createHmac('sha256',key).update('HILA-SALDO-CODIGO-V1:'+id).digest('hex');
const hash=createHash('sha256').update(expectedCode).digest('hex');
const originalId='cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const originalCode=createHmac('sha256',key).update('HILA-SALDO-CODIGO-V1:'+originalId).digest('hex');
const originalHash=createHash('sha256').update(originalCode).digest('hex');
const expires=new Date(Date.now()+30*86400000).toISOString();
let handler,q,order,mail,calls=[];
const reply=d=>new Response(JSON.stringify(d),{status:200});
const result=x=>reply({ok:true,ambiente:'produccion',...x});
const fetch=async(url,opt)=>{
 const b=opt.body?JSON.parse(opt.body):null;calls.push({url,b});
 if(url.endsWith('/hila_cancelacion_datos_prod')){if(b.p_reclamar){q.estado='solicitado';return result({...q,enviar:true});}return result(q);}
 if(url.endsWith('/hila_cancelacion_aplicar_fuentes_prod')){assert.equal(b.p_codigo,expectedCode);assert.equal(b.p_importe_mp,q.importe_centavos);q.estado='aplicado';return result({estado:'aplicado'});}
 if(url.endsWith('/hila_cancelacion_correo_prod')){return b.p_accion==='reclamar'?result({...mail,enviar:true,correo_estado:'enviando'}):result({correo_estado:b.p_proveedor?'aceptado':'revision'});}
 if(url==='https://api.resend.com/emails'){assert.deepEqual(b.to,['qa@example.invalid']);return reply({id:'mock-email'});}
 if(url.endsWith('/refund')){
  assert.equal(b.transactions[0].amount,'2850.00');
  order.status_detail='partially_refunded';order.transactions.payments[0].status_detail='partially_refunded';
  order.transactions.refunds=[{id:'REFREG1',transaction_id:q.pago_id,status:'processed',amount:'2850.00'}];return reply({});
 }
 if(url.includes('/v1/orders/'))return reply(order);
 throw Error(url);
};
vm.runInNewContext(code,{Deno:{env:{get:k=>env[k]},serve:f=>{handler=f}},TextEncoder,TextDecoder,Response,Request,URL,AbortSignal,crypto:webcrypto,fetch,console,Intl,Uint8Array});
function set({pure=false,emit=false,mixed=false}){
 const cash=pure?0:580000;
 q={id,estado:'preparado',fuentes_v2:true,solucion:emit?'saldo':'reembolso',orden_id:pure?'SALDO-'+attempt:'ORDREGABC',pago_id:pure?null:'PAYREGABC',referencia_externa:ref,
 importe_centavos:mixed?285000:0,importe_comercial_centavos:mixed?575000:580000,precio_original_centavos:cash,precio_comercial_centavos:mixed?1160000:580000,
 pagado_cliente_centavos:cash,mensualidades:pure?null:1,devuelto_previo_centavos:0,previos:[],correo_estado:'pendiente'};
 order={id:q.orden_id,external_reference:ref,currency:'MXN',country_code:'MEX',total_amount:'5800.00',total_paid_amount:'5800.00',status:'processed',status_detail:'accredited',
 transactions:{payments:[{id:q.pago_id,status:'processed',status_detail:'accredited',amount:'5800.00',paid_amount:'5800.00',payment_method:{type:'credit_card',installments:1}}],refunds:[]}};
 mail={destinatario:'qa@example.invalid',importe_centavos:q.importe_comercial_centavos,importe_mp_centavos:q.importe_centavos,orden_id:q.orden_id,lugares:1,saldo_nuevo_centavos:emit?580000:0,saldo_expira_en:'2027-07-01T06:00:00Z',saldo_codigo_hash:hash,saldo_restituido_centavos:mixed?290000:pure?580000:0,saldo_vigencia_original:expires,saldo_vencido_centavos:0,...(mixed||pure?{saldo_original_cancelacion_id:originalId,saldo_original_codigo_hash:originalHash}:{})};
}
async function run(){calls=[];const r=await handler(new Request('https://example.invalid',{method:'POST',headers:{'x-hila-internal-key':key},body:JSON.stringify({accion:'iniciar',id})}));return [r.status,await r.json()];}
(async()=>{
 set({emit:true});let [status,d]=await run();assert.equal(status,200);assert.equal(d.estado,'aplicado');assert.equal(d.importe_centavos,580000);assert.ok(!calls.some(x=>x.url.endsWith('/refund')));assert.ok(calls.find(x=>x.url==='https://api.resend.com/emails').b.text.includes(expectedCode));assert.ok(!JSON.stringify(d).includes(expectedCode));
 set({pure:true});[status,d]=await run();assert.equal(status,200);assert.equal(d.estado,'aplicado');assert.ok(!calls.some(x=>x.url.includes('api.mercadopago.com')));const restoredMail=calls.find(x=>x.url==='https://api.resend.com/emails').b;for(const body of [restoredMail.text,restoredMail.html]){assert.ok(body.includes('Saldo devuelto a tu código anterior'));assert.ok(body.includes('Tu código HILA original'));assert.ok(body.includes(originalCode));assert.ok(body.includes('su vigencia original no cambia'));assert.ok(!body.includes(expectedCode));}assert.ok(!JSON.stringify(d).includes(originalCode));
 set({mixed:true});[status,d]=await run();assert.equal(status,200);assert.equal(d.estado,'aplicado');assert.equal(d.importe_centavos,575000);assert.equal(d.importe_mp_centavos,285000);const mixedMail=calls.find(x=>x.url==='https://api.resend.com/emails').b;assert.ok(mixedMail.text.includes(originalCode));assert.ok(!mixedMail.text.includes(expectedCode));
 set({pure:true,emit:true});[status,d]=await run();assert.equal(status,200);const bothMail=calls.find(x=>x.url==='https://api.resend.com/emails').b;for(const body of [bothMail.text,bothMail.html]){assert.ok(body.includes('guarda el código privado de este correo'));assert.ok(body.includes('Para el saldo recuperado, vuelve a utilizar el código HILA original'));assert.ok(body.includes(expectedCode));assert.ok(body.includes(originalCode));}assert.ok(!JSON.stringify(d).includes(originalCode));
 // No metadata (different buyer or SQL not installed), wrong hash, same case,
 // and expired original: notification still goes out, never with an unverified code.
 for(const change of [m=>{delete m.saldo_original_cancelacion_id;delete m.saldo_original_codigo_hash;},m=>{m.saldo_original_codigo_hash='0'.repeat(64);},m=>{m.saldo_original_cancelacion_id=id;m.saldo_original_codigo_hash=hash;},m=>{m.saldo_vigencia_original=new Date(Date.now()-86400000).toISOString();}]){
  set({pure:true});change(mail);[status,d]=await run();assert.equal(status,200);assert.equal(d.correo_estado,'aceptado');const fallback=calls.find(x=>x.url==='https://api.resend.com/emails').b;for(const body of [fallback.text,fallback.html]){assert.ok(body.includes('No necesitas un código nuevo'));assert.ok(!body.includes(originalCode));assert.ok(!body.includes(expectedCode));}
 }
 set({emit:true});mail.saldo_codigo_hash='incorrecto';[status,d]=await run();assert.equal(d.correo_estado,'revision');assert.ok(!calls.some(x=>x.url==='https://api.resend.com/emails'));
 set({emit:true});env.HILA_PROD_SALDO_READY='false';[status,d]=await run();assert.equal(status,503);assert.ok(!calls.some(x=>x.url.endsWith('/refund')||x.url.endsWith('/hila_cancelacion_aplicar_fuentes_prod')));
 console.log('PASS: 10 saldo cancellation/notification scenarios, no network');
})().catch(e=>{console.error(e);process.exitCode=1});
