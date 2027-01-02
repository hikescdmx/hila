// DOM and network mocks. No browser installs, live HILA, or real inventory.
const assert=require('node:assert/strict'), fs=require('node:fs'), path=require('node:path'), vm=require('node:vm');
const source=fs.readFileSync(path.resolve(__dirname,'../../hila-landing-catalogo.js'),'utf8');
class El{
 constructor(){this.children=[];this.style={};this.dataset={};this.attrs={};this._text='';}
 set textContent(v){this._text=String(v);this.children=[];}
 get textContent(){return this._text+this.children.map(x=>x.textContent).join('');}
 append(...xs){this.children.push(...xs);}
 replaceChildren(...xs){this._text='';this.children=xs;}
 get firstElementChild(){return this.children[0];}
 get lastElementChild(){return this.children.at(-1);}
 setAttribute(k,v){this.attrs[k]=v;}
}
const mk=(e,n,date='2027-05-01')=>({experiencia_id:e,origen:'publicacion',fecha_salida:date,fecha_regreso:date,disponibles:n,precio_centavos:2000,salida_id:'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'});
const flush=()=>new Promise(resolve=>setImmediate(resolve));
async function mount(page,data,fail=false){
 const price=new El(), badge=new El(), card=new El(), link=new El();
 price.append(new El(),new El());badge.append(new El(),new El());
 link.href='https://hila.test/reservar.html?exp=kay';link.style.display='block';
 let hasNote=false,hasDetail=false, rows=data, failing=fail, calls=0, timer, clock=100000;
 class FakeDate extends Date{static now(){return clock;}}
 // Store the actual inserted note, not a copy, for repeated refresh.
 price.after=n=>{assert.equal(n.dataset.hilaDateNote,'1');hasNote=true;card.note=n;};
 card.querySelector=s=>s.includes('a[href')?link:s.includes('min-width')?badge:s.includes('baseline')?price:s.includes('data-hila-date-note')&&hasNote?card.note:null;
 link.before=n=>{hasDetail=true;link.detail=n;};
 const document={hidden:false,createElement:()=>new El(),addEventListener:()=>{},getElementById:()=>hasDetail?link.detail:null,
  querySelector:()=>null,querySelectorAll:s=>s==='.h-card'&&page==='/'?[card]:s.includes('a[href*="reservar.html?exp="]')&&page!=='/'?[link]:[]};
 const context={URL,Intl,Date:FakeDate,location:{href:'https://hila.test'+page,pathname:page},document,window:{addEventListener:()=>{}},setInterval:fn=>{timer=fn;},fetch:async(url,opts)=>{
  calls++;assert.equal(url,'/api/hila-catalogo-dinamico');assert.equal(opts.cache,'no-store');assert.equal(opts.method,'POST');return {ok:!failing,json:async()=>failing?{ok:false}:{ok:true,ambiente:'produccion',pago_habilitado:false,salidas:rows}};
 }};
 vm.runInNewContext(source,context);await flush();
 return {get note(){return card.note?.textContent;},get detail(){return link.detail;},get calls(){return calls;},
  async refresh(d,f=false){rows=d;failing=f;clock+=60000;timer();await flush();}};
}
(async()=>{
 for(const [n,expected] of [[1,'🔥 Último lugar disponible'],[2,'🔥 Últimos lugares · 2 disponibles'],[3,'🔥 Últimos lugares · 3 disponibles'],[4,'4 lugares disponibles'],[0,'Sin lugares disponibles']]){
  const p=await mount('/',[mk('kay',n)]);assert.equal(p.note,expected);
 }
 const multi=await mount('/',[mk('kay',2),mk('kay',8,'2027-05-08')]);assert.ok(multi.note.includes('2 disponibles'));assert.ok(multi.note.includes('Próxima salida · 2 fechas con cupo'));
 const invalid=await mount('/',[mk('kay',-1)]);assert.equal(invalid.note,'Sin fechas con cupo');
 const err=await mount('/',[],true);assert.equal(err.note,'Disponibilidad no consultada');
 await multi.refresh([mk('kay',4)]);assert.equal(multi.note,'4 lugares disponibles');assert.equal(multi.calls,2);
 await multi.refresh([],true);assert.equal(multi.note,'Disponibilidad no consultada');
 const detail=await mount('/kayak-xochimilco.html',[mk('kay',2),mk('kay',6,'2027-05-08'),mk('kay',0,'2027-05-15')]);
 for(const label of ['Últimos lugares · 2 disponibles','6 lugares disponibles','Agotada'])assert.ok(detail.detail.textContent.includes(label));
 assert.equal(detail.detail.children.filter(x=>x.href).length,2);
 console.log('PASS: 11 mocked landing/detail inventory scenarios, no external calls');
})().catch(e=>{console.error(e);process.exitCode=1});
