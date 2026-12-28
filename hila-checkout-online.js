/* Only used by the Cloudflare QA build; private access key never persisted. */
(function(){
'use strict';
const $=id=>document.getElementById(id),pay=$('pay'),edit=$('edit-plan'),step=document.querySelector('[data-step="2"]');
if(!pay||!step)return;
const storage='hila_online_qa_intento';
const uid=/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
let attempt=null,busy=false;
try{const s=JSON.parse(sessionStorage.getItem(storage)||'null');if(s&&uid.test(s.id)&&Array.isArray(s.experiencias)&&s.experiencias.length>=1&&s.experiencias.length<=4&&s.experiencias.every(x=>['vf','col','rap','kay'].includes(x))&&Number.isInteger(s.cantidad)&&s.cantidad>=1&&s.cantidad<=6)attempt=s;}catch{}
const panel=document.createElement('div');panel.className='group';panel.style.cssText='border:1px solid #d6e1d9;border-radius:16px;padding:16px;margin:16px 0;background:#f6f8f4';
panel.hidden=true;
panel.innerHTML='<h2 style="font-size:20px;margin:0 0 9px">Checkout de prueba conectado</h2><p class="demo-secondary" id="qa-online-info" role="status" aria-live="polite">Usa la contraseña de acceso de HILA V2. No uses datos reales.</p><label class="f">Clave de acceso de prueba<input id="qa-online-key" type="password" autocomplete="off" maxlength="256"></label><button class="btn" type="button" id="qa-online-create">Generar orden de prueba</button><a class="btn hide" id="qa-online-link" target="_blank" rel="noopener noreferrer" style="display:none;text-align:center;text-decoration:none;margin-top:8px">Abrir Mercado Pago de prueba</a><button class="btn ghost" type="button" id="qa-online-check" style="margin-top:8px">Consultar estado del pago</button><button class="back" type="button" id="qa-online-reset" hidden>Iniciar otra prueba</button>';
pay.parentNode.insertBefore(panel,pay.nextSibling);
const info=$('qa-online-info'), key=$('qa-online-key'), create=$('qa-online-create'), check=$('qa-online-check'), link=$('qa-online-link'),reset=$('qa-online-reset');
reset.style.display='none';
const msg=t=>{info.textContent=t;};
const fmt=t=>Number(t).toLocaleString('es-MX',{style:'currency',currency:'MXN'});
function toggle(){create.disabled=busy||!attempt;check.disabled=busy||!attempt;pay.disabled=!!attempt||busy;edit.disabled=!!attempt||busy;}
function selected(){return Array.from(document.querySelectorAll('#exps input[data-k]:checked'),x=>x.dataset.k);}
function showPanel(){panel.hidden=false;key.focus();}
async function request(action){
  if(!attempt||busy)return;
  const pass=key.value;if(pass.length<32){msg('Introduce tu clave HILA_PREVIEW_KEY.');return;}
  busy=true;toggle();
  try{
    const body=action==='crear'?{accion:action,intento_id:attempt.id,experiencias:attempt.experiencias,cantidad:attempt.cantidad}:{accion:action,intento_id:attempt.id};
    const res=await fetch('/api/hila-checkout',{method:'POST',headers:{'Content-Type':'application/json','x-hila-preview-key':pass},body:JSON.stringify(body),cache:'no-store'});
    const data=await res.json();if(!res.ok||!data.ok){msg(data.error||'No se pudo completar la consulta.');return;}
    if(action==='crear'){
      const url=new URL(data.checkout_url);
      if(url.origin!=='https://www.mercadopago.com.mx'||url.pathname!=='/checkout/v1/redirect'||!/^ORDTST[A-Z0-9]+$/.test(data.orden_id)||url.searchParams.get('order_id')!==data.orden_id)throw Error();
      link.href=url.href;link.classList.remove('hide');link.style.display='block';create.hidden=true;create.style.display='none';
      msg('Orden generada por '+fmt(data.total_mxn)+'. Abre Mercado Pago en otra pestaña, paga con la tarjeta de prueba y regresa aquí para consultar el estado.');
    }else if(data.reserva_confirmada){
      link.style.display='none';create.hidden=true;create.style.display='none';check.hidden=true;check.style.display='none';reset.hidden=false;reset.style.display='block';key.value='';key.parentNode.hidden=true;key.parentNode.style.display='none';
      msg('¡Pago de prueba confirmado! Supabase registró '+data.participantes+' participante(s). Importe de la reserva: '+fmt(data.total_mxn)+'. Los formularios aún no están habilitados en este flujo.');
    }else if(data.pago_verificado){
      msg('Pago acreditado; esperando a que el webhook confirme la reserva en Supabase. Vuelve a consultar en unos segundos.');
    }else{
      msg('Pago aún no verificado ('+data.estado_mp+'). No se ha confirmado la reserva. Puedes volver a consultar sin generar otro pago.');
    }
  }catch{msg('No pudimos completar la conexión. Conserva esta pestaña y consulta el estado antes de reintentar.');}
  finally{busy=false;toggle();}
}
pay.textContent='Continuar a Mercado Pago de prueba';
document.addEventListener('click',function(e){
  if(e.target!==pay)return;e.preventDefault();e.stopImmediatePropagation();
  const exps=selected(),qty=Number($('personas').value),email=$('buyer-email').value.trim();
  if(!exps.length||!Number.isInteger(qty)||qty<1||qty>6||!/^[^@\s]+@(?:[^@\s]+\.test|example\.(?:com|org|net))$/i.test(email)||!['eligibility','buyer-terms','buyer-privacy'].every(id=>$(id).checked)){$('err2').textContent='Completa el correo ficticio y confirma los tres requisitos.';$('err2').style.display='block';return;}
  $('err2').style.display='none';
  if(!attempt){attempt={id:crypto.randomUUID(),experiencias:exps,cantidad:qty};try{sessionStorage.setItem(storage,JSON.stringify(attempt));}catch{}}
  showPanel();toggle();
},true);
create.addEventListener('click',()=>request('crear'));check.addEventListener('click',()=>request('estado'));
reset.addEventListener('click',()=>{try{sessionStorage.removeItem(storage);}catch{}location.href='reservar.html';});
if(attempt){
  const recover=document.createElement('button');recover.type='button';recover.className='btn ghost';recover.textContent='Recuperar orden de prueba anterior';
  const home=document.querySelector('[data-step="1"]');
  home.insertBefore(recover,home.firstChild);
  recover.addEventListener('click',()=>{home.appendChild(panel);showPanel();msg('Consulta la orden anterior. No generes otra si ya pagaste.');});
  $('next-checkout').addEventListener('click',()=>{step.insertBefore(panel,pay.nextSibling);showPanel();});
  msg('Hay una orden de prueba en esta pestaña. Consulta el estado antes de iniciar otra.');
}
toggle();
})();
