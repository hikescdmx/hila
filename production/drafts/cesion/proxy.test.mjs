import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
const src=await readFile(new URL('../../../functions/api/hila-manager.js',import.meta.url),'utf8');
const {onRequest}=await import('data:text/javascript;base64,'+Buffer.from(src).toString('base64'));
const env={HILA_PROD_SITE_ORIGIN:'https://hilasav.mx',HILA_PROD_SUPABASE_URL:'https://dcuegwerwfqvyfievtcy.supabase.co',HILA_PROD_SUPABASE_PUBLISHABLE_KEY:'sb_publishable_mock'};
const id='00000000-0000-4000-8000-000000000000';const body={accion:'cesion',reserva_id:id,salida_id:id,numero:1,hora:'06:00',aviso:'2027-01-01T10:00',operacion:'crear'};
let calls=0;
globalThis.fetch=async(url,opts)=>{calls++;assert(url.endsWith('/hila_manager_cesion_prod'));assert(opts.headers.Authorization==='Bearer a.b.c');assert.equal(JSON.parse(opts.body).p_reserva_id,id);return new Response(JSON.stringify({ok:true,ambiente:'produccion',id,token:'a'.repeat(64),expira_en:'2027-01-08T10:00:00Z',hash:'debe omitirse'}));};
async function request(b,auth=true,origin='https://hilasav.mx'){return onRequest({env,request:new Request('https://hilasav.mx/api/hila-manager',{method:'POST',headers:{Origin:origin,'Content-Type':'application/json',...(auth?{Authorization:'Bearer a.b.c'}:{})},body:JSON.stringify(b)})});}
assert.equal((await request(body,false)).status,401);
assert.equal((await request(body,true,'https://example.invalid')).status,403);
assert.equal((await request({...body,hora:'25:00'})).status,400);
assert.equal((await request({...body,numero:7})).status,400);
assert.equal((await request({...body,operacion:'renovar'})).status,400);
assert.equal(calls,0);
const r=await request(body);assert.equal(r.status,200);const data=await r.json();assert.equal(data.token.length,64);assert(!('hash'in data));assert.equal(r.headers.get('Cache-Control'),'no-store');
assert.equal((await request({...body,operacion:'renovar',aviso:null,hora:null})).status,200);assert.equal(calls,2);
console.log('8 comprobaciones proxy cesión OK');
