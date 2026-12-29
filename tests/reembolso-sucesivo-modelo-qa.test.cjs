// HILA QA — reference model for successive cancellations. NOT used by the live checkout.
// Amounts are integer MXN cents. Keep the original purchase immutable.
'use strict';
const assert = require('node:assert/strict');
const rate = n => ({2:5,3:8,4:10}[n] || 0);
const roundPct = (c,p) => {
  assert(Number.isSafeInteger(c) && c>=0 && c<=Math.floor(Number.MAX_SAFE_INTEGER/100));
  assert(Number.isInteger(p) && p>=0 && p<=100);
  return Math.floor((c*p+50)/100);
};
function allocate(rows, pct) {
  let running=0;
  return rows.map(row=>{
    const before=running;
    running+=row.gross;
    return {...row, basis:row.gross-roundPct(running,pct)+roundPct(before,pct)};
  });
}
function initialise(seats, pct, expected) {
  assert(seats.length>0 && new Set(seats.map(s=>s.id)).size===seats.length);
  for (const s of seats) assert(Number.isSafeInteger(s.gross)&&s.gross>0&&Number.isInteger(s.person)&&s.person>0&&typeof s.id==='string');
  const active=allocate([...seats].sort((a,b)=>a.id<b.id?-1:a.id>b.id?1:0),pct);
  assert.equal(active.reduce((s,x)=>s+x.basis,0),expected,'Original purchase does not reconcile');
  return {original:expected,active,history:[],refunded:0,retained:0};
}
function quote(state, selection, reason) {
  assert(['cliente','hila','clima','cambio_hila'].includes(reason));
  assert(selection.length>0 && new Set(selection.map(x=>x.id)).size===selection.length,'Duplicate or empty selection');
  const selected=selection.map(x=>{
    const s=state.active.find(a=>a.id===x.id);
    assert(s,'Seat is not active');
    assert([0,50,100].includes(x.pct));
    assert(reason==='cliente'||x.pct===100);
    return {...s,pct:x.pct};
  });
  if(reason!=='cliente') {
    // HILA cancels an entire selected departure for every still-active person.
    for(const s of selected) assert(state.active.filter(a=>a.trip===s.trip).every(a=>selected.some(v=>v.id===a.id)));
  }
  const removed=selected.reduce((s,x)=>s+x.basis,0);
  const base=selected.reduce((s,x)=>s+roundPct(x.basis,x.pct),0);
  let remaining=state.active.filter(a=>!selected.some(s=>s.id===a.id));
  let adjustment=0;
  if(reason==='cliente') {
    for(const person of new Set(selected.map(s=>s.person))) {
      const old=remaining.filter(s=>s.person===person);
      const repriced=allocate(old,rate(old.length));
      const delta=repriced.reduce((s,x)=>s+x.basis,0)-old.reduce((s,x)=>s+x.basis,0);
      // A negative rounding correction must not silently reduce the active balance.
      if(delta>0) {
        adjustment+=delta;
        remaining=remaining.map(s=>repriced.find(x=>x.id===s.id)||s);
      }
    }
  }
  assert(adjustment<=removed,'Repricing exceeds cancelled amount; manual review');
  const refund=Math.max(0,base-adjustment);
  const retained=removed-adjustment-refund;
  assert(refund<=state.original-state.refunded&&retained>=0);
  assert.equal(remaining.reduce((s,x)=>s+x.basis,0)+state.refunded+refund+state.retained+retained,state.original,'Conservation failed');
  return {removed,base,adjustment,refund,retained,remaining,selection,reason};
}
function apply(state, {id,reference,selection,reason,confirmedAmount}) {
  assert(typeof id==='string'&&id.length>0&&typeof reference==='string'&&reference.length>0);
  const existing=state.history.find(h=>h.id===id);
  if(existing) {
    assert.equal(existing.reference,reference);
    assert.equal(existing.refund,confirmedAmount);
    assert.equal(existing.reason,reason);
    const canonical=x=>JSON.stringify([...x].sort((a,b)=>a.id<b.id?-1:a.id>b.id?1:0).map(({id,pct})=>({id,pct})));
    assert.equal(canonical(existing.selection),canonical(selection));
    return state;
  }
  assert(!state.history.some(h=>h.reference===reference),'Refund reference already used');
  const q=quote(state,selection,reason);
  assert.equal(confirmedAmount,q.refund,'Provider amount differs from quote');
  return {original:state.original,active:q.remaining,refunded:state.refunded+q.refund,retained:state.retained+q.retained,history:[...state.history,{id,reference,...q}]};
}
const seats=[
  {id:'a-1',trip:'a',person:1,gross:580000},
  {id:'a-2',trip:'a',person:2,gross:580000},
  {id:'b-1',trip:'b',person:1,gross:510000},
  {id:'b-2',trip:'b',person:2,gross:510000}
];
const initial=()=>initialise(seats,5,2071000);
const sel=(id,pct=100)=>[{id,pct}];
function run() {
 let state=initial();
 const first={id:'1',reference:'refund-1',selection:sel('a-1'),reason:'cliente',confirmedAmount:525500};
 assert.equal(quote(state,first.selection,first.reason).adjustment,25500);
 state=apply(state,first);
 assert.equal(state.active.length,3);
 assert.equal(state.original-state.refunded,1545500);
 assert.equal(apply(state,first),state);
 assert.throws(()=>apply(state,{...first,confirmedAmount:525501}));
 assert.throws(()=>apply(state,{...first,selection:sel('b-1')}));
 assert.throws(()=>quote(state,sel('a-1'),'cliente'));
 assert.throws(()=>quote(state,[...sel('b-1'),...sel('b-1')],'cliente'));
 const second={id:'2',reference:'refund-2',selection:sel('b-1'),reason:'cliente',confirmedAmount:510000};
 assert.equal(quote(state,second.selection,second.reason).refund,510000);
 assert.throws(()=>apply(state,{...second,reference:first.reference}));
 assert.throws(()=>apply(state,{...second,confirmedAmount:510001}));
 state=apply(state,second);
 assert.equal(state.active.length,2);
 assert.equal(state.refunded,1035500);
 assert.equal(state.original-state.refunded,1035500);
 state=apply(state,{id:'3',reference:'refund-3',selection:[...sel('a-2'),...sel('b-2')],reason:'cliente',confirmedAmount:1035500});
 assert.equal(state.active.length,0);
 assert.equal(state.refunded,state.original);
 let climate=initial();
 assert.throws(()=>quote(climate,sel('a-1'),'clima'));
 climate=apply(climate,{id:'1',reference:'climate-1',selection:[...sel('a-1'),...sel('a-2')],reason:'clima',confirmedAmount:1102000});
 assert.equal(climate.active.reduce((s,a)=>s+a.basis,0),969000);
 assert.equal(quote(climate,sel('b-1'),'cliente').refund,484500);
 let late=initial(), q=quote(late,sel('a-1',50),'cliente');
 assert.equal(q.refund,250000); // 50% of 551000 minus 25500
 late=apply(late,{id:'1',reference:'late-1',selection:sel('a-1',50),reason:'cliente',confirmedAmount:q.refund});
 assert.equal(late.retained,275500);
 q=quote(late,sel('b-1',0),'cliente');assert.equal(q.refund,0);
 // Cent rounding: order allocation must always match original exactly.
 const odd=[{id:'a-1',trip:'a',person:1,gross:101},{id:'b-1',trip:'b',person:1,gross:109}];
 const rounding=initialise(odd,5,199);
 assert.equal(quote(rounding,sel('a-1'),'cliente').refund,90);
 // Exhaustive sequences over four places and percentage pairs; no overlapping seats or cent leakage.
 let cases=0;
 function permute(s) {
   if(!s.active.length){assert.equal(s.refunded+s.retained,s.original);cases++;return;}
   for(const a of s.active) for(const pct of [0,50,100]) {
     const selection=sel(a.id,pct),q=quote(s,selection,'cliente'),id=String(s.history.length+1);
     permute(apply(s,{id,reference:'ref-'+id,selection,reason:'cliente',confirmedAmount:q.refund}));
   }
 }
 permute(initial());
 assert.equal(cases,1944);
 console.log('OK: 1944 sequences and targeted regression checks (QA reference model; no Mercado Pago calls).');
}
if(require.main===module)run();
module.exports={initialise,quote,apply};
