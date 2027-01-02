// Reference-model tests for the SQL allocation draft. No DB/provider calls.
// SQL assertions are also included in hila_prod_saldo_cancelacion_fuentes.sql;
// this suite does not substitute for running those assertions in PostgreSQL.
import assert from 'node:assert/strict';
import {test} from 'node:test';

function split({total,saldo,prev=0,gross,fee=0,solution='reembolso',reason='cliente',expired=false}){
  assert(total>0&&saldo>0&&saldo<=total&&prev>=0&&gross>=0&&prev+gross<=total&&fee>=0);
  assert(['reembolso','saldo'].includes(solution));
  assert(['cliente','hila','clima','cambio_hila'].includes(reason));
  assert(solution!=='saldo'||reason==='cliente');
  assert(fee===0||(solution==='reembolso'&&reason==='cliente'));
  const rounded=(n,d)=>(2n*n+d)/(2n*d);
  const credit=Number(rounded(BigInt(prev+gross)*BigInt(saldo),BigInt(total))-rounded(BigInt(prev)*BigInt(saldo),BigInt(total)));
  const cash=gross-credit,commission=Math.min(fee,cash),converted=solution==='saldo'?cash:0;
  const original=expired?0:credit;
  const lapsed=expired&&reason==='cliente'?credit:0;
  const renewed=expired&&reason!=='cliente'?credit:0;
  return {credit,cash,commission,refund:cash-commission-converted,converted,original,lapsed,renewed,newCredit:converted+renewed};
}

test('mixed 5800: 1800 saldo, 4000 cash, two cancellations',()=>{
  const a=split({total:580000,saldo:180000,gross:290000,fee:10000});
  const b=split({total:580000,saldo:180000,prev:290000,gross:290000,reason:'hila',expired:true});
  assert.equal(a.original,90000);assert.equal(a.refund,190000);
  assert.equal(b.renewed,90000);assert.equal(b.refund,200000);
  assert.equal(a.credit+b.credit,180000);
  assert.equal(a.cash+b.cash,400000);
});
test('client cancellation after original expiry cannot renew old credit',()=>{
  const r=split({total:580000,saldo:180000,gross:580000,solution:'saldo',expired:true});
  assert.equal(r.lapsed,180000);assert.equal(r.newCredit,400000);assert.equal(r.refund,0);
});
test('HILA cancellation after expiry issues only the original credit share',()=>{
  const r=split({total:580000,saldo:180000,gross:580000,reason:'hila',expired:true});
  assert.equal(r.renewed,180000);assert.equal(r.newCredit,180000);assert.equal(r.refund,400000);
});
test('full saldo cannot become external cash or incur a payment commission',()=>{
  const r=split({total:400000,saldo:400000,gross:400000,fee:1000});
  assert.equal(r.refund,0);assert.equal(r.commission,0);assert.equal(r.original,400000);
});
test('zero entitlement creates no money or credit',()=>{
  const r=split({total:400000,saldo:400000,gross:0,fee:1000});
  assert.equal(r.refund,0);assert.equal(r.original,0);assert.equal(r.newCredit,0);
});
test('50 percent after discount is allocated without changing eligibility',()=>{
  const r=split({total:580000,saldo:180000,gross:145000});
  assert.equal(r.credit,45000);assert.equal(r.refund,100000);
});
test('every partition of small totals conserves every cent',()=>{
  for(let total=1;total<=60;total++)for(let saldo=1;saldo<=total;saldo++)for(let first=0;first<=total;first++){
    const a=split({total,saldo,gross:first}),b=split({total,saldo,prev:first,gross:total-first});
    assert.equal(a.credit+b.credit,saldo);
    assert.equal(a.cash+b.cash,total-saldo);
    for(const x of [a,b]){
      assert(x.credit>=0&&x.cash>=0);
      assert.equal(x.original+x.renewed+x.lapsed,x.credit);
      assert.equal(x.refund+x.commission+x.converted,x.cash);
    }
  }
});
test('invalid overrefund, commission in HILA cancellation and credit conversion rejected',()=>{
  assert.throws(()=>split({total:100,saldo:50,prev:80,gross:21}));
  assert.throws(()=>split({total:100,saldo:50,gross:100,fee:1,reason:'hila'}));
  assert.throws(()=>split({total:100,saldo:50,gross:100,fee:1,solution:'saldo'}));
});
