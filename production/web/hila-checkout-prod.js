// HILA: saldo depende de los interruptores de lanzamiento.
(()=>{
"use strict";
const $=id=>document.getElementById(id), Q=new URLSearchParams(location.search);
const exp={vf:["Hike + vía ferrata","Mineral del Chico, Hidalgo","vf1.jpg","via-ferrata.html"],col:["Nevado de Colima","Jalisco","col1.jpg","nevado-de-colima.html"],rap:["Rapel en Corral de Piedra","Amanalco, Edomex","rap1.jpg","rapel-corral-de-piedra.html"],kay:["Kayak al amanecer","Xochimilco, CDMX","kay1.jpg","kayak-xochimilco.html"]};
const ids=Object.keys(exp),uuid=/^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/i;
const fmt=n=>new Intl.NumberFormat("es-MX",{style:"currency",currency:"MXN"}).format(n/100);
const date=s=>new Intl.DateTimeFormat("es-MX",{day:"numeric",month:"short",year:"numeric",timeZone:"UTC"}).format(new Date(s+"T12:00:00Z"));
function range(s){return date(s.fecha_salida)+(s.fecha_salida===s.fecha_regreso?"":" – "+date(s.fecha_regreso));}
const key="hila_prod_checkout_v1";
let rows=[],selected={},qty=Number(Q.get("p"))||1,quote=null,open=false,sitekey="",sequence=0,busy=false,attempt=null,token="",widget=null,loadChallenge=null;
let saldoOpen=false,saldoQuote=null;
const codeOk=v=>/^[a-f0-9]{64}$/.test(v);
qty=Number.isInteger(qty)&&qty>=1&&qty<=6?qty:1;
const make=(tag,value,cls)=>{const x=document.createElement(tag);if(value)x.textContent=value;if(cls)x.className=cls;return x;};
const err=(id,t)=>{$(id).textContent=t||"";};
async function api(path,b){
 const r=await fetch(path,{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(b),cache:"no-store",credentials:"same-origin",signal:AbortSignal.timeout(65000)});
 const d=await r.json();if(!r.ok||d.ok!==true){const e=Error(d.error||"No se pudo verificar la solicitud.");e.status=r.status;throw e;}return d;
}
const catalog=b=>api("/api/hila-catalogo-dinamico",b), checkout=b=>api("/api/hila-checkout",b);
function selections(){return ids.map(i=>selected[i]).filter(Boolean);}
function validQuote(q){return q&&q.ambiente==="produccion"&&q.moneda==="MXN"&&Number.isInteger(q.cantidad)&&q.cantidad>=1&&q.cantidad<=6&&Number.isInteger(q.total_centavos)&&q.total_centavos>0&&Number.isInteger(q.subtotal_centavos)&&Number.isInteger(q.descuento_centavos)&&[0,5,8,10].includes(q.descuento_pct)&&q.subtotal_centavos-q.descuento_centavos===q.total_centavos&&Array.isArray(q.salidas)&&q.salidas.length>=1&&q.salidas.length<=4&&q.salidas.every(s=>ids.includes(s.experiencia_id)&&uuid.test(s.salida_id)&&Number.isInteger(s.precio_centavos));}
function summary(node,q){node.replaceChildren();for(const s of q.salidas){const line=make("div","","l");line.append(make("span",exp[s.experiencia_id][0]+" · "+q.cantidad+" persona(s)"),make("strong",fmt(s.precio_centavos*q.cantidad)));node.append(line);}for(const [label,money] of [["Subtotal",fmt(q.subtotal_centavos)],...(q.descuento_pct?[["Descuento "+q.descuento_pct+"%","−"+fmt(q.descuento_centavos)]]:[]),["Total MXN",fmt(q.total_centavos)]]){const l=make("div","","l"+(label==="Total MXN"?" tot":""));l.append(make("span",label),make("strong",money));node.append(l);}}
function show(id){for(const x of ["plan","buyer","payment"])$(x).hidden=x!==id;window.scrollTo(0,0);}
function draw(){
 const root=$("experience-list");root.replaceChildren();
 for(const i of ids){const [name,loc,img]=exp[i],item=make("div","","experience"),image=make("img"),wrap=make("div"),label=make("label",name),sub=make("div",loc,"loc"),sel=make("select");image.src="/"+img;image.alt="";sel.id="date-"+i;label.htmlFor=sel.id;const empty=make("option","No incluir");empty.value="";sel.append(empty);
 const options=rows.filter(s=>s.experiencia_id===i&&s.disponibles>=qty);for(const s of options){const o=make("option",range(s)+" · "+fmt(s.precio_centavos)+" por persona");o.value=s.salida_id;sel.append(o);}
 if(!options.length){empty.textContent="Sin fechas con cupo";sel.disabled=true;}if(!options.some(s=>s.salida_id===selected[i]))delete selected[i];sel.value=selected[i]||"";
 sel.addEventListener("change",()=>{if(sel.value)selected[i]=sel.value;else delete selected[i];refreshQuote();});
 wrap.append(label,sub,sel);item.append(image,wrap);root.append(item);
 }
}
async function refreshQuote(){const s=++sequence,arr=selections();quote=null;$("next").disabled=true;err("plan-error","");
 if(!arr.length){$("total").textContent="Elige una fecha para consultar el total.";return;}
 $("total").textContent="Consultando precio y cupo…";
 try{const d=await catalog({accion:"cotizar",salidas:arr,cantidad:qty});if(s!==sequence)return;if(!validQuote(d)||d.cantidad!==qty||d.salidas.length!==arr.length||!d.salidas.every(x=>arr.includes(x.salida_id)))throw Error("No se pudo validar la cotización.");quote=d;summary($("total"),d);$("next").disabled=!open;}
 catch(e){if(s!==sequence)return;$("total").textContent="Cotización no disponible.";err("plan-error",e.message);}
}
function save(){try{if(attempt)sessionStorage.setItem(key,JSON.stringify(attempt));else sessionStorage.removeItem(key);}catch{}}
function restore(){try{const x=JSON.parse(sessionStorage.getItem(key)||"null");if(x&&uuid.test(x.id)&&validQuote(x.quote)&&["en_curso","pagada","liberado"].includes(x.state)&&(x.saldo_centavos===undefined||Number.isInteger(x.saldo_centavos)&&x.saldo_centavos>=0&&x.saldo_centavos<=x.quote.total_centavos))return x;}catch{}return null;}
function drawSaldo(){
 const box=$("saldo-box"),area=$("saldo-summary"),code=$("saldo-code"),locked=!!attempt;
 box.hidden=locked?!(attempt.saldo_centavos>0):!saldoOpen;
 $("saldo-apply").hidden=locked;$("saldo-remove").hidden=locked;
 area.replaceChildren();
 if(saldoQuote||locked&&attempt.saldo_centavos>0){
  const amount=locked?attempt.saldo_centavos:saldoQuote.saldo_aplicado_centavos;
  for(const [label,money] of [["Saldo aplicado","−"+fmt(amount)],["Total a pagar",fmt(quote.total_centavos-amount)],...(!locked?[["Saldo que conservas",fmt(saldoQuote.saldo_restante_centavos)]]:[])]){
   const l=make("div","","l");l.append(make("span",label),make("strong",money));area.append(l);
  }
  if(!locked)$("saldo-msg").textContent="Vigencia original: "+new Intl.DateTimeFormat("es-MX",{dateStyle:"medium",timeZone:"America/Mexico_City"}).format(new Date(saldoQuote.saldo_expira_en));
  else $("saldo-msg").textContent="Vuelve a ingresar el mismo código de saldo para retomar el intento.";
 }else $("saldo-msg").textContent="";
 $("pay").textContent=(saldoQuote&&saldoQuote.importe_mp_centavos===0||locked&&attempt.saldo_centavos===quote.total_centavos&&attempt.saldo_centavos>0)?"Confirmar con saldo HILA":"Preparar pago con Mercado Pago";
}
function payReady(){
 const code=$("saldo-code").value.trim().toLowerCase();
 const needsCode=attempt?attempt.saldo_centavos>0:!$("saldo-box").hidden&&!!code;
 const unapplied=needsCode&&(attempt?!codeOk(code):!saldoQuote||saldoQuote.code!==code||saldoQuote.email!==$("email").value.trim().toLowerCase());
 $("pay").disabled=busy||!token||!open||unapplied;
 $("saldo-apply").disabled=busy||!token||!saldoOpen||!codeOk(code)||!$("email").validity.valid||!$("email").value.trim();
}
async function challenge(){
 if(!open)return;
 if(!loadChallenge){loadChallenge=new Promise((resolve,reject)=>{if(window.turnstile){resolve();return;}const s=make("script");s.src="https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit";s.async=true;s.onload=resolve;s.onerror=reject;document.head.append(s);});}
 try{await loadChallenge;token="";if(widget!==null)window.turnstile.remove(widget);widget=window.turnstile.render("#challenge",{sitekey,action:"hila_checkout",size:"flexible",callback:t=>{token=t;payReady();},"expired-callback":()=>{token="";payReady();},"error-callback":()=>{token="";payReady();err("buyer-error","No se pudo completar la verificación de seguridad.");}});payReady();}
 catch{err("buyer-error","No se pudo cargar la verificación de seguridad. Recarga la página.");}
}
function resetChallenge(){token="";if(widget!==null&&window.turnstile)window.turnstile.reset(widget);payReady();}
async function buyer(q,locked){quote=q;saldoQuote=null;$("saldo-code").value="";drawSaldo();summary($("buyer-summary"),q);const req=$("requirements");req.replaceChildren();for(const s of q.salidas){const a=make("a","Requisitos: "+exp[s.experiencia_id][0]);a.href="/"+exp[s.experiencia_id][3];a.target="_blank";a.rel="noopener noreferrer";const p=make("p");p.append(a);req.append(p);}$("back").hidden=locked;show("buyer");err("buyer-error","");await challenge();}
function status(title,desc){show("payment");$("payment-title").textContent=title;$("payment-status").textContent=desc;err("payment-error","");$("success-icon").hidden=true;$("mp-link").hidden=true;$("verify").hidden=false;$("retry").hidden=true;$("home").hidden=true;}
function confirmed(source){attempt.state="pagada";save();status("¡Tu aventura está confirmada!",(source==="saldo"?"Tu reserva quedó cubierta con saldo HILA.":source==="mixto"?"Tu saldo y el pago de la diferencia quedaron confirmados.":"Mercado Pago confirmó el pago.")+" Recibirás en el correo que registraste tu confirmación y el acceso privado a Mi aventura. Revisa también la carpeta de correo no deseado.");$("success-icon").hidden=false;$("verify").hidden=true;$("home").hidden=false;}
function released(){attempt.state="liberado";save();status("La orden ya no está activa","El servidor verificó que esta orden fue cancelada o expiró sin cobro. Puedes volver y elegir una nueva salida.");$("verify").hidden=true;$("home").hidden=false;}
async function verify(){
 if(!attempt||busy)return;busy=true;$("verify").disabled=true;err("payment-error","");$("payment-status").textContent="Comprobando el estado de tu reserva…";
 try{const d=await checkout({accion:"verificar",intento_id:attempt.id});if(d.estado==="pagada"&&d.confirmada===true)confirmed(d.fuente);else if(d.estado==="liberado")released();else{$("payment-status").textContent="Todavía no se ha confirmado tu pago. Si ya pagaste, no vuelvas a pagar; verifica nuevamente más tarde o consulta con HILA.";$("retry").hidden=!open||!$("mp-link").hidden;}}
 catch(e){$("payment-status").textContent="No pudimos confirmar el estado. Conserva este intento y no generes otra orden.";err("payment-error",e.message);$("retry").hidden=e.status!==404||!open;}
 finally{busy=false;$("verify").disabled=false;}
}
$("saldo-code").addEventListener("input",()=>{if(!attempt){saldoQuote=null;drawSaldo();}payReady();});
$("email").addEventListener("input",()=>{if(!attempt){saldoQuote=null;drawSaldo();}payReady();});
$("saldo-remove").addEventListener("click",()=>{if(!attempt&&!busy){$("saldo-code").value="";saldoQuote=null;drawSaldo();payReady();}});
$("saldo-apply").addEventListener("click",async()=>{
 if(busy||attempt||!saldoOpen||!token||!quote)return;
 const code=$("saldo-code").value.trim().toLowerCase(),email=$("email").value.trim().toLowerCase(),q=quote;
 if(!codeOk(code)||!$("email").validity.valid||!email)return;
 busy=true;payReady();err("buyer-error","");
 try{
  const d=await checkout({accion:"cotizar_saldo",salidas:q.salidas.map(s=>s.salida_id),cantidad:q.cantidad,correo:email,codigo:code,turnstile:token});
  if(quote!==q||email!==$("email").value.trim().toLowerCase()||code!==$("saldo-code").value.trim().toLowerCase())return;
  if(d.total_centavos!==q.total_centavos||!(Number.isInteger(d.saldo_aplicado_centavos)&&d.saldo_aplicado_centavos>0&&d.saldo_aplicado_centavos<=q.total_centavos)||
   d.importe_mp_centavos!==q.total_centavos-d.saldo_aplicado_centavos)throw Error("La cotización cambió. Vuelve a consultar.");
  saldoQuote={...d,code,email};drawSaldo();
 }catch(e){saldoQuote=null;drawSaldo();err("buyer-error",e.message);}
 finally{busy=false;resetChallenge();}
});
$("qty").value=String(qty);$("qty").addEventListener("change",()=>{qty=Number($("qty").value);draw();refreshQuote();});
$("next").addEventListener("click",()=>{if(open&&quote&&!attempt)buyer(quote,false);});
$("back").addEventListener("click",()=>{if(!attempt)show("plan");});
$("retry").addEventListener("click",()=>{if(attempt&&open&&!busy)buyer(attempt.quote,true);});
$("verify").addEventListener("click",verify);
$("home").addEventListener("click",()=>{attempt=null;save();});
$("buyer-form").addEventListener("submit",async e=>{e.preventDefault();if(busy||!open||!quote||!token||$("pay").disabled||!$("buyer-form").reportValidity())return;
 if(!attempt){attempt={id:crypto.randomUUID(),quote,state:"en_curso",saldo_centavos:saldoQuote?.saldo_aplicado_centavos||0};save();}
 const code=$("saldo-code").value.trim().toLowerCase();
 if(attempt.saldo_centavos>0&&!codeOk(code)){err("buyer-error","Ingresa el mismo código de saldo.");return;}
 busy=true;payReady();err("buyer-error","");
 const payload={accion:"crear",intento_id:attempt.id,salidas:attempt.quote.salidas.map(s=>s.salida_id),cantidad:attempt.quote.cantidad,total_centavos:attempt.quote.total_centavos,nombre:$("name").value.trim(),correo:$("email").value.trim(),acepta_requisitos:$("eligible").checked,acepta_terminos:$("terms").checked,acepta_privacidad:$("privacy").checked,turnstile:token,...(attempt.saldo_centavos>0?{codigo:code,saldo_centavos:attempt.saldo_centavos}:{})};
 try{status("Preparando tu pago","Estamos creando la orden. No cierres esta página.");$("verify").disabled=true;
 const d=await checkout(payload);
 if(d.estado==="created"){status("Completa tu pago en Mercado Pago","Abre Mercado Pago en otra pestaña para pagar. Cuando termines, regresa aquí y verifica el estado.");$("mp-link").href=d.checkout_url;$("mp-link").hidden=false;}
 else if(d.estado==="confirmado"){status("Verifica tu reserva","Consulta el estado verificado de esta reserva.");}
 else status("Consulta tu pago","Ya hay una orden asociada. Verifica el estado; no generes otro pago.");
 }catch(e){status("La operación requiere revisión","No crees otra reserva ni pagues dos veces. Verifica primero el estado de este mismo intento.");err("payment-error",e.message);$("retry").hidden=false;}
 finally{busy=false;$("verify").disabled=false;$("saldo-code").value="";saldoQuote=null;resetChallenge();}
});
async function init(){
 const restored=restore();if(restored){attempt=restored;quote=restored.quote;status("Retoma tu reserva","Hay un intento guardado en esta pestaña. Verifica si el pago quedó confirmado. No generes otra orden.");}
 try{const d=await checkout({accion:"estado"});open=d.ventas_habilitadas===true&&typeof d.sitekey==="string"&&d.sitekey.length>0;sitekey=open?d.sitekey:"";saldoOpen=open&&d.saldos_habilitados===true;if(saldoOpen){$("buyer").querySelector(".lead").textContent="Confirma tu reserva. Cada participante completará su perfil después de la confirmación.";$("buyer").querySelector("p.note:last-of-type").textContent="Si debes pagar una diferencia, el cobro se realiza directamente en Mercado Pago. HILA no solicita tus datos de tarjeta.";}$("closed").hidden=open;}catch{open=false;}
 if(restored){await verify();return;}
 try{const d=await catalog({accion:"catalogo"});if(d.ambiente!=="produccion"||!Array.isArray(d.salidas))throw Error("Catálogo no disponible.");rows=d.salidas.filter(s=>ids.includes(s.experiencia_id)&&typeof s.salida_id==="string"&&uuid.test(s.salida_id)&&Number.isInteger(s.precio_centavos)&&s.precio_centavos>0&&Number.isInteger(s.disponibles)&&s.disponibles>=0&&/^\d{4}-\d{2}-\d{2}$/.test(s.fecha_salida)&&/^\d{4}-\d{2}-\d{2}$/.test(s.fecha_regreso));
 const requested=(Q.get("exp")||"").split(",").filter(i=>ids.includes(i)), salida=Q.get("salida");
 for(const i of requested){const opts=rows.filter(s=>s.experiencia_id===i&&s.disponibles>=qty);const only=opts.find(s=>s.salida_id===salida)|| (opts.length===1?opts[0]:null);if(only)selected[i]=only.salida_id;}
 draw();refreshQuote();}
 catch(e){$("experience-list").textContent="No pudimos consultar las fechas. Recarga la página para volver a intentarlo.";err("plan-error",e.message);}
}
init();
})();

