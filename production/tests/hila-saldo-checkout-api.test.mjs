// Cloudflare Pages mock; no external requests or real credentials.
import assert from 'node:assert/strict';
import fs from 'node:fs';
const source=fs.readFileSync(new URL('../../functions/api/hila-checkout.js',import.meta.url),'utf8');
const {onRequest}=await import('data:text/javascript;base64,'+Buffer.from(source).toString('base64'));
const id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',salida='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',site='https://hilasav.mx';
const env={HILA_PROD_SITE_ORIGIN:site,HILA_PROD_SUPABASE_URL:'https://dcuegwerwfqvyfievtcy.supabase.co',HILA_PROD_SUPABASE_PUBLISHABLE_KEY:'sb_publishable_mock',HILA_PROD_EDGE_KEY:'x'.repeat(44),HILA_PROD_CHECKOUT_READY:'true',HILA_PROD_TURNSTILE_SITE_KEY:'testkey',HILA_PROD_TURNSTILE_SECRET:'testsecret'};
let calls=[],dbSaldo=false,vSuccess=true,rate=true,legacy=false;
const j=(d)=>new Response(JSON.stringify(d),{status:200});
globalThis.fetch=async(url,opt)=>{
 const body=JSON.parse(opt.body);calls.push([url,body]);
 if(url.endsWith('/hila_estado_checkout_prod'))return j({ok:true,ambiente:'produccion',ventas_habilitadas:true,saldos_habilitados:dbSaldo});
 if(url.endsWith('/siteverify'))return j({success:vSuccess,hostname:'hilasav.mx',action:'hila_checkout'});
 if(url.endsWith('/hila-pagos-prod')){
  if(body.accion==='cotizar_saldo')return j({ok:true,ambiente:'produccion',moneda:'MXN',total_centavos:580000,saldo_disponible_centavos:180000,saldo_aplicado_centavos:180000,importe_mp_centavos:400000,saldo_restante_centavos:0,saldo_expira_en:'2027-07-01T00:00:00Z',codigo:body.codigo});
  if(body.accion==='crear')return j({ok:true,ambiente:'produccion',intento_id:id,estado:'created',total_centavos:580000,...(!legacy?{importe_mp_centavos:580000-(body.saldo_centavos||0)}:{}),checkout_url:'https://www.mercadopago.com.mx/checkout/v1/redirect?order_id=ORDMOCK'});
 }
 throw Error('unexpected '+url);
};
const req=async(b,origin=site)=>{
 calls=[];const r=await onRequest({request:new Request(site+'/api/hila-checkout',{method:'POST',headers:{Origin:origin,'Content-Type':'application/json','CF-Connecting-IP':'192.0.2.4'},body:JSON.stringify(b)}),env});
 return [r.status,await r.json()];
};
const quote={accion:'cotizar_saldo',salidas:[salida],cantidad:1,correo:'qa@example.invalid',codigo:'a'.repeat(64),turnstile:'test'};
const create={accion:'crear',intento_id:id,salidas:[salida],cantidad:1,total_centavos:580000,nombre:'QA comprador',correo:'qa@example.invalid',acepta_requisitos:true,acepta_terminos:true,acepta_privacidad:true,turnstile:'test'};
let [status,d]=await req({accion:'estado'});assert.equal(d.saldos_habilitados,false);
[status,d]=await req(create);assert.equal(status,200);
legacy=true;[status,d]=await req(create);assert.equal(status,200);legacy=false;
[status,d]=await req(quote);assert.equal(status,503);assert.equal(calls.length,1);
dbSaldo=true;env.HILA_PROD_SALDO_READY='true';[status,d]=await req(quote);assert.equal(status,503);
env.HILA_PROD_SALDO_RATE_LIMIT={limit:async()=>({success:rate})};rate=false;[status,d]=await req(quote);assert.equal(status,429);
rate=true;vSuccess=false;[status,d]=await req(quote);assert.equal(status,403);vSuccess=true;
[status,d]=await req(quote);assert.equal(status,200);assert.equal(d.importe_mp_centavos,400000);assert.equal(d.codigo,undefined);
[status,d]=await req({...create,codigo:quote.codigo,saldo_centavos:180000});assert.equal(status,200);assert.equal(calls.at(-1)[1].saldo_centavos,180000);
legacy=true;[status,d]=await req({...create,codigo:quote.codigo,saldo_centavos:180000});assert.equal(status,502);
[status,d]=await req(quote,'https://example.invalid');assert.equal(status,403);assert.equal(calls.length,0);
delete env.HILA_PROD_SALDO_RATE_LIMIT;legacy=false;
env.HILA_PROD_SALDO_WAF_READY='true';[status,d]=await req(quote);assert.equal(status,200);assert.equal(d.importe_mp_centavos,400000);
env.HILA_PROD_SALDO_WAF_READY='false';[status,d]=await req(quote);assert.equal(status,503);
console.log('PASS: 13 Pages API scenarios, no external requests');
