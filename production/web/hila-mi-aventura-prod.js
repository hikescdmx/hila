(()=>{
"use strict";
const $=id=>document.getElementById(id);
let token=location.hash.slice(1);if(location.hash)history.replaceState(null,"",location.pathname);
const valid=t=>/^[a-f0-9]{64}$/.test(t);
const links=new Map();let timer,busy=false,closed=false;
async function api(accion,extra={}){
 const r=await fetch("/api/hila-mi-aventura",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({accion,token,...extra}),cache:"no-store",credentials:"same-origin",signal:AbortSignal.timeout(22000)});
 const d=await r.json();if(!r.ok||d.ok!==true)throw Error(d.error||"No se pudo completar la solicitud.");return d;
}
function msg(t){$("feedback").textContent=t;}
function make(tag,text,cls){const e=document.createElement(tag);if(text)e.textContent=text;if(cls)e.className=cls;return e;}
function btn(text,cls,fn){const b=make("button",text,"btn "+cls);b.type="button";b.addEventListener("click",fn);return b;}
async function copy(text){try{await navigator.clipboard.writeText(text);msg("Enlace copiado.");}catch{msg("No se pudo copiar. Selecciona el enlace y cópialo manualmente.");}}
function render(personas){
 const active=personas.filter(p=>p.activo),done=active.filter(p=>p.registro_completo).length,pct=active.length?Math.round(done/active.length*100):0;
 $("progress-text").textContent=done+" de "+active.length+" registrados"+(personas.some(p=>p.cedido)?" · HILA gestiona los lugares cedidos":"");$("percentage").textContent=pct+"%";$("fill").style.width=pct+"%";$("track").setAttribute("aria-valuenow",pct);$("all-ready").hidden=!active.length||done!==active.length||personas.some(p=>p.cedido);
 const root=$("people");root.replaceChildren();
 for(const p of personas){const item=make("article","","person"),head=make("div","","head"),who=make("div","","who");who.append(make("strong","Participante "+p.numero),make("small",!p.activo?(p.cedido?"Lugar cedido":"Lugar no activo"):(p.registro_completo?"Registro completado":"Registro pendiente")+(p.cedido?" · Conserva otras salidas":"")));head.append(make("div",String(p.numero),"avatar"),who,make("span",!p.activo?(p.cedido?"Cedido":"No activo"):p.registro_completo?"Completo":"Pendiente","pill"+(p.registro_completo&&p.activo?" done":"")));item.append(head);
 if(p.activo&&!p.registro_completo){const buttons=make("div","","buttons");const old=links.get(p.numero);
 const issue=btn(old?"Renovar invitación":"Generar invitación","",async()=>{if(busy||closed)return;if(old&&!confirm("¿Renovar el enlace? El anterior dejará de funcionar."))return;busy=true;issue.disabled=true;msg("Generando invitación…");try{const d=await api("invitacion",{numero:p.numero});if(!valid(d.token))throw Error("Invitación inválida.");if(closed)return;links.set(p.numero,location.origin+"/registro.html#"+d.token);render(personas);msg("Invitación lista para compartir.");}catch(e){msg(e.message);}finally{busy=false;issue.disabled=false;}});
 buttons.append(issue);if(old){const input=make("input");input.type="text";input.readOnly=true;input.value=old;input.setAttribute("aria-label","Enlace privado del participante "+p.numero);input.style.cssText="width:100%;margin:12px 0 0;padding:10px;border:1px solid #c4cec1;border-radius:10px;font:inherit";item.append(input);buttons.append(btn("Copiar enlace","secondary",()=>copy(old)));const share=make("a","Enviar por WhatsApp","btn secondary");share.href="https://wa.me/?text="+encodeURIComponent("¡Nos vamos de aventura con HILA! Completa tu registro individual aquí: "+old);share.target="_blank";share.rel="noopener noreferrer";buttons.append(share);}item.append(buttons);}else links.delete(p.numero);
 root.append(item);}
}
async function refresh(){if(closed||busy)return;busy=true;try{const d=await api("organizador");if(closed)return;$("loading").hidden=true;$("dashboard").hidden=false;render(d.participantes);$("sync").textContent="Progreso actualizado · "+new Date().toLocaleTimeString("es-MX",{hour:"2-digit",minute:"2-digit"});}
 catch(e){if(closed)return;if($("dashboard").hidden){$("load-title").textContent="No pudimos abrir tu aventura";$("load-message").textContent=e.message+" Abre tu enlace privado original.";}else{$("sync").textContent=e.message;if(e.message.includes("vencido"))close();}}
 finally{busy=false;}}
function close(){closed=true;clearInterval(timer);token="";links.clear();$("people").replaceChildren();$("dashboard").hidden=true;$("loading").hidden=false;$("load-title").textContent="Acceso cerrado";$("load-message").textContent="Vuelve desde el enlace privado que recibiste.";}
$("copy-dashboard").addEventListener("click",()=>copy(location.origin+"/mi-aventura.html#"+token));
$("close-access").addEventListener("click",close);
if(valid(token)){refresh();timer=setInterval(()=>{if(!document.activeElement?.closest("#people"))refresh();},20000);}else{$("load-title").textContent="Tu aventura tiene un acceso privado";$("load-message").textContent="Abre el enlace que recibiste con tu reserva confirmada.";}
})();

