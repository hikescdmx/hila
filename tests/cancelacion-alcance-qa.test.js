// UI scope regression: execute the actual Manager predicate; no browser or provider calls.
const assert=require('node:assert/strict');
const source=require('node:fs').readFileSync(require('node:path').join(__dirname,'../manager.html'),'utf8');
const expression=source.match(/const partialScope=(.*);/)[1];
const eligible=new Function('d','c','return '+expression);
const data=(flag,n=2,s=2)=>({cancelacion_por_experiencia_qa:flag,participantes:Array(n).fill({}),salidas:Array(s).fill({})});
const selection=(n,s)=>({solicitud:{numeros:Array(n).fill(1),salidas:Array(s).fill('id')}});
for(const [flag,n,s,expected] of [[false,1,1,false],[false,1,2,true],[false,2,1,false],[true,1,1,true],[true,2,1,true],[true,1,2,true],[true,2,2,false],[true,0,1,false],[true,1,0,false]])assert.equal(eligible(data(flag),selection(n,s)),expected);
assert.equal(eligible(data(true,1,2),selection(1,1)),true);
assert.equal(eligible(data(true,1,1),selection(1,1)),false);
console.log('PASS: 11 escenarios de selección parcial en Manager');
