(()=>{'use strict';
const files={'via-ferrata':'vf','nevado-de-colima':'col','rapel-corral-de-piedra':'rap','kayak-xochimilco':'kay'};
const code=a=>{try{const u=new URL(a.href,location.href);return u.searchParams.get('exp')||files[u.pathname.split('/').pop().replace('.html','')];}catch{return null;}};
const page=files[location.pathname.split('/').pop().replace('.html','')];
const supported=new Set(['base_qa','publicacion_nueva_qa','publicacion_base_qa']);
const money=n=>new Intl.NumberFormat('es-MX',{style:'currency',currency:'MXN',maximumFractionDigits:n%100?2:0,minimumFractionDigits:n%100?2:0}).format(n/100);
const fmt=(s,opts)=>new Intl.DateTimeFormat('es-MX',{...opts,timeZone:'UTC'}).format(new Date(s+'T12:00:00Z'));
const date=s=>fmt(s,{day:'numeric',month:'short',year:'numeric'});
const range=s=>date(s.fecha_salida)+(s.fecha_salida===s.fecha_regreso?'':' – '+date(s.fecha_regreso));
let rows=[],err=false;
const dates=c=>rows.filter(s=>s.experiencia_id===c&&supported.has(s.origen)).sort((a,b)=>a.fecha_salida.localeCompare(b.fecha_salida));
const open=c=>dates(c).filter(s=>s.disponibles>0);
const price=c=>{const list=open(c);if(!list.length)return 'Consultar';const values=list.map(s=>s.precio_centavos);return (new Set(values).size>1?'Desde ':'')+money(Math.min(...values));};
const note=c=>{const a=open(c);return a.length?(a.length===1?range(a[0]):a.length+' fechas disponibles')+' · '+price(c):err?'No disponible por el momento':dates(c).length?'Sin lugares disponibles':'Sin fechas disponibles';};
function draw(loading=false){
 const status=c=>loading?'Consultando fechas…':note(c);
 for(const card of document.querySelectorAll('.h-card')){
  const a=card.querySelector('a[href*="reservar.html?exp="]');if(!a)continue;const c=code(a),d=open(c)[0];
  const badge=card.querySelector('span[style*="min-width: 58px"]');if(badge){badge.firstElementChild.textContent=loading?'…':d?fmt(d.fecha_salida,{day:'numeric'}):'—';badge.lastElementChild.textContent=loading?'Fechas':d?fmt(d.fecha_salida,{month:'short'}):err?'Consulta':'Sin cupo';}
  const p=card.querySelector('[style*="align-items: baseline"]');if(p){p.firstElementChild.textContent=loading?'…':price(c);p.lastElementChild.textContent=open(c).length?'MXN por persona':'';}
  a.textContent='Ver fechas';a.setAttribute('aria-label','Ver fechas de la experiencia');
  let n=card.querySelector('[data-hila-date-note]');if(!n&&p){n=document.createElement('p');n.dataset.hilaDateNote='1';n.style.cssText='font-size:13px;margin:5px 0 0;color:#fff';p.after(n);}if(n)n.textContent=loading?'Consultando disponibilidad…':open(c).length?open(c).length+' '+(open(c).length===1?'fecha con cupo':'fechas con cupo'):err?'Disponibilidad no consultada':'Sin fechas con cupo';
 }
 for(const a of document.querySelectorAll('.pk-r, #c-list a')){const c=code(a);if(!c)continue;const n=a.querySelector('small')||a.querySelector('span[style*="font-size:13px"]');if(n)n.textContent=status(c);}
 for(const l of document.querySelectorAll('.lq-exp')){const input=l.querySelector('input');const c=input.value;l.querySelector('small').textContent=status(c);input.disabled=loading||!open(c).length;if(input.disabled)input.checked=false;}
 if(page){
  const a=open(page),d=a[0];
  const p=document.querySelector('span[style*="font-size: 24px"]');if(p)p.textContent=loading?'Consultando…':price(page);
  for(const n of document.querySelectorAll('div[style*="font-size: 11px"]')){const k=n.textContent.trim();if(!['Salida','Regreso','Fecha'].includes(k)||!n.nextElementSibling)continue;n.nextElementSibling.textContent=loading?'…':d?date(k==='Regreso'?d.fecha_regreso:d.fecha_salida):'Por confirmar';}
  const m=document.querySelector('.m-bar');if(m){m.firstElementChild.firstElementChild.textContent=loading?'Consultando…':price(page);m.firstElementChild.lastElementChild.textContent=status(page);}
  const links=[...document.querySelectorAll('a[href*="reservar.html?exp="]')].filter(x=>code(x)===page);links.forEach(x=>x.textContent='Ver fechas');
  const main=links.find(x=>x.style.display==='block');if(main){let box=document.getElementById('hila-dates');if(!box){box=document.createElement('div');box.id='hila-dates';box.style.cssText='margin:14px 0;display:grid;gap:8px;font-size:14px';main.before(box);}box.replaceChildren();if(loading){box.textContent='Consultando fechas…';}else if(err){box.textContent='No pudimos consultar las fechas. Intenta de nuevo al reservar.';}else{const items=dates(page);if(!items.length)box.textContent='No hay fechas publicadas por ahora.';for(const s of items){const row=document.createElement(s.disponibles>0?'a':'div');row.style.cssText='display:block;border:1px solid #d7dfd5;border-radius:10px;padding:10px 12px;text-decoration:none;color:#214c36;background:#f7faf5';if(s.disponibles>0)row.href='reservar.html?exp='+page+'&salida='+encodeURIComponent(s.salida_id);const b=document.createElement('strong');b.textContent=range(s);const t=document.createElement('div');t.textContent=money(s.precio_centavos)+' MXN · '+(s.disponibles>0?s.disponibles+' '+(s.disponibles===1?'lugar libre':'lugares libres'):'Agotada');row.append(b,t);box.append(row);}}}
 }
}
draw(true);fetch('/api/hila-catalogo-dinamico',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({accion:'catalogo'}),cache:'no-store'}).then(async r=>{const d=await r.json();if(!r.ok||d.ok!==true||d.ambiente!=='prueba'||d.pago_habilitado!==false||!Array.isArray(d.salidas))throw Error('Catálogo no disponible');rows=d.salidas.filter(s=>s.experiencia_id&&Number.isInteger(s.precio_centavos)&&Number.isFinite(s.disponibles));}).catch(()=>{err=true;rows=[];}).finally(()=>draw());
})();