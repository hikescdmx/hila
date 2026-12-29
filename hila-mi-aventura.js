/* Mi aventura: private QA dashboard, status polling; no personal data. */
(function(){
'use strict';
const $=id=>document.getElementById(id), pattern=/^[0-9a-f-]{36}\.\d{10}\.[0-9a-f]{64}$/, storage='hila_organizer_qa_v1';
let access='',busy=false,issuing=false,last='',timer=null,participants=[],links=new Map();
const fragment=new URLSearchParams(location.hash.slice(1)).get('acceso');
const recoveryMode=!fragment&&new URLSearchParams(location.search).get('recuperar')==='1';
if(location.hash)history.replaceState(null,'',location.pathname);
try{
 if(fragment&&pattern.test(fragment)){access=fragment;sessionStorage.setItem(storage,access);}
 else if(!fragment&&!recoveryMode){const old=sessionStorage.getItem(storage);if(old&&pattern.test(old))access=old;}
}catch{}
function node(tag,cls,t){const n=document.createElement(tag);if(cls)n.className=cls;if(t)n.textContent=t;return n;}
function stop(){if(timer)clearInterval(timer);timer=null;}
function locked(message){
 stop();access='';links.clear();try{sessionStorage.removeItem(storage);}catch{}
 $('dashboard').hidden=true;$('loading').hidden=false;$('load-title').textContent='Necesitas tu enlace privado';$('load-message').textContent=message;$('recover').hidden=false;
}
function urlFor(page,key,value){const u=new URL('/'+page,location.origin);u.hash=new URLSearchParams({[key]:value}).toString();return u.href;}
function feedback(s){$('feedback').textContent=s;}
async function request(accion,numero){
 if(!access)throw Error('No hay acceso privado.');
 const r=await fetch('/api/hila-mi-aventura',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({accion,acceso:access,...(numero?{numero}:{})}),cache:'no-store',redirect:'error'});
 const d=await r.json();
 if(r.status===403){locked('El enlace privado es inválido o venció. Recupera la reserva de prueba.');throw Error('Acceso privado vencido o inválido.');}
 if(!r.ok||d.ok!==true||d.ambiente!=='prueba')throw Error(d.error||'No se pudo consultar el estado.');
 return d;
}
async function copy(value,label){try{await navigator.clipboard.writeText(value);feedback(label);}catch{feedback('No se pudo copiar. Usa la opción de abrir o compartir el enlace.');}}
function action(text,secondary,fn){const b=node('button','btn'+(secondary?' secondary':''),text);b.type='button';b.addEventListener('click',fn);return b;}
function anchor(text,href,secondary){const a=node('a','btn'+(secondary?' secondary':''),text);a.href=href;a.target='_blank';a.rel='noopener noreferrer';return a;}
function render(){
 const n=participants.filter(p=>p.estado!=='cancelado').length,done=participants.filter(p=>p.estado==='completado').length,percent=Math.round(100*done/Math.max(n,1));
 $('progress-text').textContent=done+' de '+n+' listos';$('percentage').textContent=percent+'%';$('fill').style.width=percent+'%';$('track').setAttribute('aria-valuenow',String(percent));
 $('all-ready').hidden=done!==n;$('hero-title').textContent=done===n?'¡Tu grupo está listo!':'Mi aventura';
 $('hero-description').textContent=participants.some(p=>p.estado==='cancelado')?'Tu reserva fue actualizada. Los lugares activos conservan sus experiencias.':done===n?'Todos los perfiles de prueba están completos. ¡Aventura en camino!':'Tu lugar ya está reservado. Invita a tus acompañantes para preparar juntos la salida.';
 const root=$('people');root.replaceChildren();
 for(const p of participants){
  const complete=p.estado==='completado',cancelled=p.estado==='cancelado';if(complete||cancelled)links.delete(p.numero);
  const item=node('article','person'),head=node('div','head'),avatar=node('div','avatar',cancelled?'×':complete?'✓':String(p.numero)),who=node('div','who');
  who.append(node('strong','',p.numero===1?'Participante 1 · Tu lugar':'Participante '+p.numero),node('small','',cancelled?'Lugar cancelado · No requiere registro':complete?'Registro completado':p.numero===1?'Completa tu registro o invita a alguien':'Invita a un acompañante'));
  head.append(avatar,who,node('span','pill'+(complete?' done':''),cancelled?'Cancelado':complete?'Listo':'Pendiente'));item.append(head);
  if(!complete&&!cancelled){
   const row=node('div','buttons'),href=links.get(p.numero);
   if(href){
    if(p.numero===1)row.append(anchor('Completar mi registro',href,false));
    const text='¡Nos vamos de aventura con Hila! Tu lugar ya está reservado. Completa tu registro individual de prueba aquí: '+href+'\nNo introduzcas datos reales.';
    row.append(anchor('Compartir por WhatsApp','https://wa.me/?text='+encodeURIComponent(text),p.numero===1),
      action('Copiar invitación',true,()=>copy(href,'Invitación copiada. Envíala solo a este participante.')),
      action('Renovar enlace',true,()=>issue(p.numero,true)));
   }else row.append(action(p.numero===1?'Preparar mi acceso':'Preparar invitación',false,()=>issue(p.numero,false)));
   item.append(row);
  }
  root.append(item);
 }
}
async function sync(force=false){
 if(!access||busy||issuing||(!force&&document.hidden))return;busy=true;
 try{
  const d=await request('estado'),ps=d.participantes;
  if(!Array.isArray(ps)||ps.length<1||ps.length>6||ps.some((p,i)=>p.numero!==i+1||!['pendiente','completado','cancelado'].includes(p.estado)))throw Error('Respuesta no validada.');
  const snapshot=JSON.stringify(ps);
  participants=ps;
  if(snapshot!==last){last=snapshot;render();}
  $('loading').hidden=true;$('dashboard').hidden=false;$('sync').textContent='Progreso actualizado automáticamente · '+new Date().toLocaleTimeString('es-MX',{hour:'2-digit',minute:'2-digit'});
  $('sync').classList.remove('error');
 }catch(e){if(access){$('sync').textContent='No se pudo actualizar. Se reintentará automáticamente.';$('sync').classList.add('error');$('load-title').textContent='Conectando con tu aventura…';$('load-message').textContent='No pudimos consultar el estado. Reintentaremos en unos segundos.';}}
 finally{busy=false;}
}
async function issue(num,renew){
 if(issuing||busy||!access)return;
 if(!confirm(renew?'Renovar este enlace invalidará el anterior. ¿Continuar?':'Se preparará un enlace privado de 24 horas. Si ya existía uno, se invalidará. ¿Continuar?'))return;
 issuing=true;feedback('Preparando invitación…');
 $('people').querySelectorAll('button').forEach(b=>b.disabled=true);
 try{
  const d=await request('emitir',num);
  if(d.numero!==num||!(/^[a-f0-9]{64}$/).test(d.token))throw Error('Invitación no validada.');
  links.set(num,urlFor('registro-qa.html','token',d.token));render();feedback('Invitación lista. Compártela con una sola persona.');
 }catch(e){feedback(e.message||'No se pudo generar el acceso.');}
 finally{issuing=false;$('people').querySelectorAll('button').forEach(b=>b.disabled=false);sync(true);}
}
$('copy-dashboard').addEventListener('click',()=>{if(access)copy(urlFor('mi-aventura.html','acceso',access),'Tu enlace privado se copió. Guárdalo para volver a Mi aventura.');});
$('close-access').addEventListener('click',()=>{if(confirm('¿Cerrar el acceso de este dispositivo? Asegúrate de haber guardado tu enlace privado.'))locked('Tu acceso se cerró en este dispositivo. Vuelve con el enlace privado que guardaste.');});
window.addEventListener('focus',()=>sync(true));document.addEventListener('visibilitychange',()=>{if(!document.hidden)sync(true);});
if(recoveryMode){
 $('load-title').textContent='Recuperar reserva de prueba';$('load-message').textContent='No inicia otro pago. Solo permite recuperar una reserva QA ya confirmada por Supabase.';
 $('qa-recovery').hidden=false;$('recover').hidden=true;
 $('qa-recover-submit').addEventListener('click',async()=>{
  const btn=$('qa-recover-submit'),id=$('qa-attempt').value.trim(),key=$('qa-key').value;
  if(btn.disabled)return;
  if(!/^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/.test(id)||key.length<32){$('qa-recover-status').textContent='Introduce el ID y la clave de prueba correctos.';return;}
  btn.disabled=true;$('qa-recover-status').textContent='Verificando reserva existente…';
  try{
   const r=await fetch('/api/hila-mi-aventura',{method:'POST',headers:{'Content-Type':'application/json','x-hila-preview-key':key},body:JSON.stringify({accion:'crear',intento_id:id}),cache:'no-store',redirect:'error'});
   const d=await r.json();if(!r.ok||d?.ok!==true||d.ambiente!=='prueba'||!pattern.test(d.acceso||'')||!d.acceso.startsWith(id+'.'))throw Error(d.error||'No se recuperó la reserva.');
   $('qa-key').value='';location.assign(urlFor('mi-aventura.html','acceso',d.acceso));
  }catch(e){$('qa-recover-status').textContent=e.message||'No se pudo recuperar la reserva de prueba.';}
  finally{btn.disabled=false;}
 });
 return;
}
if(!access){locked('Abre el enlace privado de Mi aventura que recibiste al confirmar tu reserva.');return;}
sync(true);timer=setInterval(()=>sync(false),15000);
})();
