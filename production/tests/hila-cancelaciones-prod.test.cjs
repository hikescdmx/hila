const vm=require('node:vm'),assert=require('node:assert/strict');
const src=require('node:fs').readFileSync(require('node:path').join(__dirname,'../supabase/functions/hila-reembolsos-prod/index.ts'),'utf8');
const id='4f8c10c0-ae58-4f96-8d92-b221c4b7a1a7',order='ORD123',payment='PAY123';
const data={ok:true,ambiente:'produccion',id,estado:'preparado',orden_id:order,pago_id:payment,referencia_externa:'hila-prod-'+id,importe_centavos:2000,precio_original_centavos:2000,pagado_cliente_centavos:2000,mensualidades:1,devuelto_previo_centavos:0,previos:[],correo_estado:'pendiente'};
const orig={id:order,external_reference:data.referencia_externa,currency:'MXN',country_code:'MEX',total_amount:'20.00',total_paid_amount:'20.00',status:'processed',status_detail:'accredited',transactions:{payments:[{id:payment,status:'processed',status_detail:'accredited',amount:'20.00',paid_amount:'20.00',payment_method:{type:'debit_card',installments:1}}]}};
const ref=(id,amount)=>({id,status:'processed',transaction_id:payment,amount});
const withRefs=(o,rs,full=false)=>({...o,status:full?'refunded':'processed',status_detail:full?'refunded':'partially_refunded',transactions:{payments:o.transactions.payments.map(p=>({...p,status_detail:full?'refunded':'partially_refunded'})),refunds:rs}});
async function run({q={},initial='preparado',first=orig,after=withRefs(orig,[ref('REF123','20.00')],true),ready=true,auth=true,accion='iniciar',claim=true,failPost=false}={}){
 let state=initial,posts=0,applies=0,attempted=false,handler,body;
 const env={SUPABASE_URL:'https://dcuegwerwfqvyfievtcy.supabase.co',HILA_PROD_EDGE_KEY:'x'.repeat(40),MP_PROD_ACCESS_TOKEN:'APP_USR-oh',SUPABASE_SECRET_KEYS:JSON.stringify({default:'sb_secret_fake'}),HILA_PROD_REFUNDS_READY:String(ready)};
 const result=o=>new Response(JSON.stringify(o),{status:200});
 const fetch=async(url,opts)=>{
  if(url.endsWith('hila_cancelacion_datos_prod')){const b=JSON.parse(opts.body);let enviar=false;if(b.p_reclamar&&claim&&state==='preparado'){state='solicitado';enviar=true;}return result({...data,...q,estado:state,enviar});}
  if(url.endsWith('hila_cancelacion_aplicar_prod')){applies++;state='aplicado';return result({ok:true,ambiente:'produccion'});}
  if(url.endsWith('/refund')){posts++;attempted=true;assert.equal(opts.headers['X-Idempotency-Key'],id);body=JSON.parse(opts.body);if(failPost)throw Error('network');return result({});}
  return result(attempted?after:first);
 };
 vm.runInNewContext(src,{Deno:{env:{get:k=>env[k]},serve:h=>handler=h},fetch,Response,TextEncoder,AbortSignal,URL,Intl});
 const res=await handler(new Request('https://fake.test',{method:'POST',headers:{'x-hila-internal-key':auth?'x'.repeat(40):'wrong'},body:JSON.stringify({id,accion})}));
 return {status:res.status,body:await res.json(),posts,applies,refundBody:body};
}
// The exact production email renderer uses a synthetic fixture; no network, DB or payment.
const ctx={Deno:{serve:()=>{}},TextEncoder,Intl};
vm.createContext(ctx);vm.runInContext(src,ctx);
const render=vm.runInContext('renderCancellation',ctx);
for(const mail of [
 {orden_id:'ORD<TEST>',lugares:1,importe_centavos:1687,importe_mp_centavos:1687},
 {orden_id:'ORD123',lugares:2,importe_centavos:4000,importe_mp_centavos:4316},
 {orden_id:'ORD123',lugares:1,importe_centavos:0,importe_mp_centavos:0}
]){
 const e=render(mail);
 assert.match(e.html,/<html lang="es">/);assert.match(e.html,/hila-email-logo\.png/);
 assert.match(e.html,/CANCELACIÓN CONFIRMADA/);assert.ok(!e.html.includes('ORD<TEST>'));
 assert.match(e.text,/Importe de devolución HILA/);
 if(mail.importe_centavos===0){assert.match(e.html,/No corresponde devolución/);assert.doesNotMatch(e.html,/Mercado Pago confirmó/);}
 else {assert.match(e.html,/Mercado Pago confirmó/);assert.ok(e.html.includes((mail.importe_mp_centavos/100).toFixed(2)));}
}

(async()=>{
 let r=await run();assert.equal(r.body.estado,'aplicado');assert.equal(r.posts,1);assert.deepEqual(r.refundBody,{});
 r=await run({q:{importe_centavos:1000},after:withRefs(orig,[ref('REF123','10.00')])});assert.equal(r.body.estado,'aplicado');assert.equal(r.refundBody.transactions[0].amount,'10.00');
 r=await run({q:{importe_centavos:1000,devuelto_previo_centavos:1000,previos:[{referencia:'REF123',importe:1000}]},first:withRefs(orig,[ref('REF123','10.00')]),after:withRefs(orig,[ref('REF123','10.00'),ref('REF456','10.00')],true)});assert.equal(r.body.estado,'aplicado');assert.equal(r.posts,1);
 r=await run({q:{importe_centavos:0}});assert.equal(r.body.estado,'aplicado');assert.equal(r.posts,0);assert.equal(r.applies,1);
 const financed={...orig,total_paid_amount:'23.00',transactions:{payments:[{...orig.transactions.payments[0],paid_amount:'23.00',payment_method:{type:'credit_card',installments:3}}]}};
 r=await run({q:{pagado_cliente_centavos:2300,mensualidades:3},first:financed,after:withRefs(financed,[ref('REF123','23.00')],true)});assert.equal(r.body.estado,'aplicado');assert.equal(r.body.importe_mp_centavos,2300);
 for(const months of [6,9,12,18,24]){const fin={...financed,transactions:{payments:[{...financed.transactions.payments[0],payment_method:{type:'credit_card',installments:months}}]}};r=await run({q:{pagado_cliente_centavos:2300,mensualidades:months},first:fin,after:withRefs(fin,[ref('REF123','23.00')],true)});assert.equal(r.body.estado,'aplicado');}
 const invalid={...financed,transactions:{payments:[{...financed.transactions.payments[0],payment_method:{type:'credit_card',installments:25}}]}};
 r=await run({q:{pagado_cliente_centavos:2300,mensualidades:25},first:invalid});assert.equal(r.status,409);assert.equal(r.posts,0);
 r=await run({q:{pagado_cliente_centavos:2300,mensualidades:3,importe_centavos:1000},first:financed,after:withRefs(financed,[ref('REF123','10.00')])});assert.equal(r.body.estado,'aplicado');
 r=await run({initial:'solicitado',first:withRefs(orig,[ref('REF123','20.00')],true)});assert.equal(r.body.estado,'aplicado');assert.equal(r.posts,0);
 r=await run({after:withRefs(orig,[ref('REF123','10.00')],true)});assert.equal(r.body.estado,'revision');assert.equal(r.applies,0);
 r=await run({first:withRefs(orig,[ref('REF123','10.00')])});assert.equal(r.posts,0);assert.equal(r.status,409);
 r=await run({ready:false});assert.equal(r.posts,0);assert.equal(r.status,503);
 r=await run({auth:false});assert.equal(r.posts,0);assert.equal(r.status,401);
 r=await run({claim:false});assert.equal(r.posts,0);assert.equal(r.body.estado,'revision');
 r=await run({failPost:true,after:orig});assert.equal(r.body.estado,'revision');assert.equal(r.posts,1);assert.equal(r.applies,0);
 r=await run({accion:'consultar'});assert.equal(r.posts,0);assert.equal(r.body.estado,'preparado');
 console.log('20 cancellation mock tests + 3 email rendering scenarios passed; no external calls');
})().catch(e=>{console.error(e);process.exit(1)});