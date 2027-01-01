const vm=require('node:vm'),assert=require('node:assert/strict');
const src=require('node:fs').readFileSync(require('node:path').join(__dirname,'../supabase/functions/hila-reembolsos-prod/index.ts'),'utf8');
const id='4f8c10c0-ae58-4f96-8d92-b221c4b7a1a7',order='ORD123',payment='PAY123';
const data={ok:true,ambiente:'produccion',id,estado:'preparado',orden_id:order,pago_id:payment,referencia_externa:'hila-prod-'+id,importe_centavos:2000};
const original={id:order,external_reference:data.referencia_externa,currency:'MXN',country_code:'MEX',total_amount:'20.00',total_paid_amount:'20.00',status:'processed',status_detail:'accredited',transactions:{payments:[{id:payment,status:'processed',status_detail:'accredited',amount:'20.00',paid_amount:'20.00',payment_method:{type:'debit_card'}}]}};
const refund={...original,status:'refunded',transactions:{...original.transactions,refunds:[{id:'REF123',status:'processed',transaction_id:payment,amount:'20.00'}]}};
async function run({initial='preparado',first=original,after=refund,ready=true,auth=true,accion='iniciar',claim=true,failPost=false}={}){
 let state=initial,posts=0,applies=0,attempted=false,handler;
 const env={SUPABASE_URL:'https://dcuegwerwfqvyfievtcy.supabase.co',HILA_PROD_EDGE_KEY:'x'.repeat(40),MP_PROD_ACCESS_TOKEN:'APP_USR-oh',SUPABASE_SECRET_KEYS:JSON.stringify({default:'sb_secret_fake'}),HILA_PROD_REFUNDS_READY:String(ready)};
 const result=o=>new Response(JSON.stringify(o),{status:200});
 const fetch=async(url,opts)=>{
  if(url.endsWith('hila_reembolso_datos_prod')){const b=JSON.parse(opts.body);let enviar=false;if(b.p_reclamar&&claim&&state==='preparado'){state='solicitado';enviar=true;}return result({...data,estado:state,enviar});}
  if(url.endsWith('hila_reembolso_aplicar_prod')){assert.equal(JSON.parse(opts.body).p_importe,2000);applies++;state='confirmado';return result({ok:true,ambiente:'produccion'});}
  if(url.endsWith('/refund')){posts++;attempted=true;assert.equal(opts.headers['X-Idempotency-Key'],id);assert.equal(opts.body,'{}');if(failPost)throw Error('network');return result({});}
  return result(attempted?after:first);
 };
 vm.runInNewContext(src,{Deno:{env:{get:k=>env[k]},serve:h=>handler=h},fetch,Response,TextEncoder,AbortSignal,URL});
 const res=await handler(new Request('https://fake.test',{method:'POST',headers:{'x-hila-internal-key':auth?'x'.repeat(40):'wrong'},body:JSON.stringify({id,accion})}));
 return {status:res.status,body:await res.json(),posts,applies};
}
(async()=>{
 let r=await run();assert.equal(r.body.estado,'confirmado');assert.equal(r.posts,1);assert.equal(r.applies,1);
 r=await run({initial:'solicitado',first:refund});assert.equal(r.body.estado,'confirmado');assert.equal(r.posts,0);assert.equal(r.applies,1);
 r=await run({after:{...refund,transactions:{...refund.transactions,refunds:[{...refund.transactions.refunds[0],amount:'10.00'}]}}});assert.equal(r.body.estado,'revision');assert.equal(r.applies,0);
 r=await run({first:{...original,total_paid_amount:'30.00'}});assert.equal(r.posts,0);assert.equal(r.status,409);
 r=await run({ready:false});assert.equal(r.posts,0);assert.equal(r.status,503);
 r=await run({auth:false});assert.equal(r.posts,0);assert.equal(r.status,401);
 r=await run({claim:false});assert.equal(r.posts,0);assert.equal(r.body.estado,'revision');
 r=await run({failPost:true,after:original});assert.equal(r.body.estado,'revision');assert.equal(r.posts,1);assert.equal(r.applies,0);
 r=await run({accion:'consultar'});assert.equal(r.posts,0);assert.equal(r.body.estado,'preparado');
 console.log('9 mock tests passed; no external provider calls');
})().catch(e=>{console.error(e);process.exit(1)});