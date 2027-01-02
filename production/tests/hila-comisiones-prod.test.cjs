const vm=require('node:vm'),assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const code=fs.readFileSync(path.join(__dirname,'../supabase/functions/hila-reembolsos-prod/index.ts'),'utf8');
const ctx={Deno:{serve:()=>{}},TextEncoder,TextDecoder,Response,AbortSignal,URL,Intl};
vm.createContext(ctx);vm.runInContext(code,ctx);
const parse=vm.runInContext('parseFeeReport',ctx);
const keys=['external_reference','operation_id','status','operation_type','transaction_amount','mercadopago_fee','marketplace_fee','shipping_cost','coupon_fee','net_received_amount','installments','financing_fee','sub_unit'];
const reference='hila-prod-00000000-0000-4000-8000-000000000001',s={referencia:reference,total_centavos:4000,mensualidades:3};
const row=[reference,'123456789','approved','regular_payment','40.00','-6.26','0.00','0.00','0.00','33.74','3','0.00','Checkout Pro'];
const report=(r=row,sep=';')=>keys.map(k=>'Campo ('+k+')').join(sep)+'\r\n'+r.join(sep);
assert.equal(parse(report(),s).importe_centavos,626);
assert.equal(parse(report(row,','),s).operacion,'123456789');
assert.equal(parse(report(row.map(x=>x.replace(/^(\-?\d+)\.(\d+)$/,'$1,$2'))),s).importe_centavos,626);
assert.equal(parse(report()+ '\n'+row.join(';'),s),null);
assert.equal(parse(report(row.map((x,i)=>i===4?'41.00':x)),s),null);
assert.equal(parse(report(row.map((x,i)=>i===11?'1.00':x)),s),null);
assert.equal(parse(report(row.map((x,i)=>i===9?'33.75':x)),s),null);
assert.equal(parse(report(row.map((x,i)=>i===0?'other':x)),s),null);
assert.equal(parse(report(row.map((x,i)=>i===10?'6':x)),s),null);
assert.equal(parse(report(row.map((x,i)=>i===5?'0.00':x)),s),null);
assert.equal(parse(report(row.map((x,i)=>i===12?'Point':x)),s),null);
const lookup=vm.runInContext('consultarComision',ctx),rid='00000000-0000-4000-8000-000000000002',uid='00000000-0000-4000-8000-000000000003';
let state='nuevo',calls=[],actions=[];
const response=(x,code=200)=>new Response(JSON.stringify(x),{status:code});
const rpc=async(n,b)=>{assert.equal(n,'hila_comision_reporte_prod');assert.equal(b.p_reserva_id,rid);actions.push(b.p_accion);
 if(b.p_accion==='consultar')return {...s,estado:state,desde:'2027-01-01T06:00:00.000+00:00',hasta:'2027-01-02T05:59:59.999+00:00',reporte_id:uid,importe_centavos:626,evidencia:'Reporte MP'};
 if(b.p_accion==='reclamar'){state='solicitando';return {enviar:true};}
 if(b.p_accion==='asociar'){assert.equal(b.p_reporte_id,uid);state='pendiente';return {};}
 if(b.p_accion==='verificar'){assert.equal(b.p_importe,626);assert.equal(b.p_operacion,'123456789');state='verificado';return {estado:state,importe_centavos:626,evidencia:'Reporte MP'};}
 if(b.p_accion==='revision'){state='revision';return {};}
 throw Error('Unexpected RPC');};
ctx.fetch=async(url,opts)=>{calls.push([url,opts.method]);if(url.endsWith('/config'))return response({documents:{data:{columns:keys.map(key=>({key}))}}});
 if(url.endsWith('/statements')&&opts.method==='POST')return response({record_id:uid});
 if(url.endsWith('/statements/'+uid))return response({id:uid,status:'available'});
 if(url.endsWith('/download?format=CSV'))return new Response(report());
 throw Error('Unexpected URL');};
(async()=>{
 let r=await lookup(rpc,'mock',rid);assert.equal((await r.json()).estado,'pendiente');
 r=await lookup(rpc,'mock',rid);assert.equal((await r.json()).estado,'verificado');
 const n=calls.length;r=await lookup(rpc,'mock',rid);assert.equal((await r.json()).importe_centavos,626);assert.equal(calls.length,n);
 assert.equal(calls.filter(x=>x[1]==='POST').length,1);assert.ok(!calls.some(x=>x[0].includes('/refund')));
 console.log('11 CSV validation scenarios + async report lifecycle and cached lookup PASS (mock only)');
})().catch(e=>{console.error(e);process.exit(1)});
