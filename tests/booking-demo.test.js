// Dependency-free flow/DOM-event contract test. Browser visual QA is separate.
'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const root=path.resolve(__dirname,'..'),html=fs.readFileSync(path.join(root,'reservar.html'),'utf8'),script=fs.readFileSync(path.join(root,'hila-booking.js'),'utf8'),index=fs.readFileSync(path.join(root,'index.html'),'utf8');
class Element{
 constructor(id,classes=[]){this.id=id;this.attrs={};this.events={};this.style={};this.dataset={};this.type='';this.value='';this.checked=false;this.disabled=false;this.textContent='';this.inert=false;this._html='';this.classes=new Set(classes);this.classList={add:c=>this.classes.add(c),remove:c=>this.classes.delete(c),contains:c=>this.classes.has(c),toggle:(c,b)=>{if(b===undefined)b=!this.classes.has(c);b?this.classes.add(c):this.classes.delete(c);return b;}};}
 addEventListener(name,fn){this.events[name]=fn;}
 fire(name='click'){if(name==='click'&&this.disabled)return;const fn=this.events[name];if(fn)fn.call(this,{target:this,preventDefault(){}});}
 focus(){}
 closest(){return this.label;}
 set innerHTML(value){this._html=value;if(this.id==='exps'){this.inputs=Array.from(value.matchAll(/data-k="([^"]+)"\s*(checked)?/g),m=>{const e=new Element(m[1]);e.dataset.k=m[1];e.checked=!!m[2];e.label=new Element();return e;});}if(this.id==='participant-list'){this.buttons=Array.from(value.matchAll(/data-participant="(\d+)"\s*(disabled)?/g),m=>{const e=new Element();e.dataset.participant=m[1];e.disabled=!!m[2];return e;});}}
 get innerHTML(){return this._html;}
 querySelectorAll(q){if(q.includes('input'))return this.inputs||[];if(q.includes('participant'))return this.buttons||[];if(q.includes('payment')||q==='button')return this.paymentButtons||[];return [];}
 querySelector(q){if(q.includes('data-k'))return (this.inputs||[]).find(e=>q.includes('"'+e.dataset.k+'"'));return this.querySelectorAll(q)[0];}
}
function harness(search,reduced=false){
 const els=new Map();
 for(const m of html.matchAll(/<(\w+)[^>]*\bid="([^"]+)"[^>]*>/g)){const e=new Element(m[2],m[0].includes('class="hide"')?['hide']:[]);e.type=m[0].includes('type="checkbox"')?'checkbox':m[1]==='input'?'text':m[1];els.set(m[2],e);}
 // All sections & payment options are tied to the real markup.
 const sections=Array.from(html.matchAll(/<section data-step="(\d+)"([^>]*)>/g),m=>{const e=new Element();e.dataset.step=m[1];e.heading=new Element();return e;});
 const markers=Array.from({length:5},()=>new Element());
 els.get('mp').paymentButtons=Array.from(html.matchAll(/data-payment="([^"]+)"/g),m=>{const e=new Element();e.dataset.payment=m[1];return e;});
 const doc={activeElement:null,getElementById:id=>{assert.ok(els.has(id),'Missing ID: '+id);return els.get(id);},querySelectorAll:q=>q==='[data-step]'?sections:markers,querySelector:q=>sections.find(x=>q.includes('"'+x.dataset.step+'"')).heading,addEventListener(){}};
 const context={document:doc,window:{scrollTo(){},matchMedia:()=>({matches:reduced}),setTimeout:()=>1,clearTimeout(){}},location:{search,href:''},console:{debug(){}},URLSearchParams,Intl};vm.runInNewContext(script,context);
 const $=id=>els.get(id),click=id=>$(id).fire(),stage=n=>assert.equal($('flow').dataset.stage,String(n));
 function pay(){ $('buyer-email').value='buyer@example.test';for(const id of ['eligibility','buyer-terms','buyer-privacy'])$(id).checked=true;click('pay');assert($('mp').classList.contains('on')); }
 function result(status){$('mp').paymentButtons.find(e=>e.dataset.payment===status).fire();}
 function form(i){$('participant-list').buttons[i].fire();click('fill-demo');}
 function consent(){for(const id of ['mayor','priv','saludOk'])$(id).checked=true;}
 return {$,click,stage,pay,result,form,consent};
}
assert(!index.includes('id="f-nombre"'),'Landing still collects personal information');
assert(index.includes('checkout:\'1\'')&&index.includes('reservar.html?'));
assert(!script.includes('localStorage')&&!script.includes('sessionStorage')&&!script.includes('fetch(')&&!script.includes("'purchase'"));
assert(!html.includes('googletagmanager.com')&&!index.includes('googletagmanager.com'));
const h=harness('?exp=vf,kay&p=2&checkout=1');h.stage(2);
assert(h.$('sum2').innerHTML.includes('12,920'));h.click('pay');assert(h.$('err2').textContent.includes('ficticio'));
h.pay();h.result('rejected');h.stage(3);assert(h.$('payment-celebration').classList.contains('hide'));assert.equal(h.$('celebration-fx').innerHTML,'');assert(h.$('after-payment').classList.contains('hide'));h.click('retry-payment');h.stage(2);assert(h.$('sum2').innerHTML.includes('12,920'));
h.pay();h.result('pending');h.stage(3);assert(h.$('payment-celebration').classList.contains('hide'));assert.equal(h.$('celebration-fx').innerHTML,'');assert(h.$('after-payment').classList.contains('hide'));h.click('after-payment');h.stage(3);
h.click('review-payment');h.result('approved');h.stage(3);assert(!h.$('payment-celebration').classList.contains('hide'));assert.equal((h.$('celebration-fx').innerHTML.match(/<i /g)||[]).length,56);h.click('after-payment');h.stage(4);assert.equal(h.$('celebration-fx').innerHTML,'');
assert.equal(h.$('participant-list').buttons.length,2);assert(h.$('finish').disabled);
h.$('participant-list').buttons[0].fire();h.click('save-participant');assert(h.$('err4').textContent.includes('obligatorios'));h.click('fill-demo');h.click('save-participant');assert(h.$('err4').textContent.includes('consentimiento'));
h.consent();h.click('save-participant');assert(h.$('participant-progress').textContent.includes('1 de 2'));assert.equal(h.$('participant-meter-fill').style.width,'50%');assert.equal(h.$('salud').value,'');assert(h.$('finish').disabled);
h.form(1);h.consent();h.click('save-participant');assert(!h.$('finish').disabled);h.click('finish');h.stage(5);
const all=harness('?exp=vf,col,rap,kay&p=6');all.stage(1);assert(all.$('sum1').innerHTML.includes('87,480'));
const invalid=harness('?exp=invalid,col,col&p=20&paso=4');invalid.stage(1);assert.equal(invalid.$('personas').value,'1');assert.equal(invalid.$('exps').inputs.filter(e=>e.checked).length,1);
const reduced=harness('?exp=vf&checkout=1',true);reduced.pay();reduced.result('approved');assert.equal(reduced.$('celebration-fx').innerHTML,'');assert(!reduced.$('payment-celebration').classList.contains('hide'));reduced.click('after-payment');reduced.stage(4);
for (const f of ['via-ferrata.html','nevado-de-colima.html','rapel-corral-de-piedra.html','kayak-xochimilco.html']){
 const page=fs.readFileSync(path.join(root,f),'utf8');assert(page.includes('Después del pago, cada participante completa su registro.'));assert(!/Antes de pagar te hacemos|antes de cobrarte/i.test(page));
}
console.log('OK: confeti exclusivo para aprobación, limpieza al avanzar, movimiento reducido, progreso y coherencia de fichas.');
console.log('OK: selección, descuentos, validación, tres estados de pago, acceso bloqueado, consentimiento individual, limpieza de datos y finalización.');
