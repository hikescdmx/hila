(()=>{
"use strict";
const $=id=>document.getElementById(id);
const token=location.hash.slice(1);if(location.hash)history.replaceState(null,"",location.pathname);
const valid=/^[a-f0-9]{64}$/.test(token);
let version="",step=1,busy=false,esCesion=false;
const sections=[...document.querySelectorAll("[data-section]")];
const status=t=>{$("status").textContent=t;};
async function api(accion,extra={}){
 const r=await fetch("/api/hila-registro",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({accion,token,...extra}),cache:"no-store",credentials:"same-origin",signal:AbortSignal.timeout(22000)});
 const d=await r.json();if(!r.ok||d.ok!==true)throw Error(d.error||"No se pudo completar la solicitud.");return d;
}
function show(n){step=n;sections.forEach((s,i)=>s.hidden=i!==n-1);for(let i=1;i<=4;i++)$("s"+i).classList.toggle("on",i<=n);$("kicker").textContent="Paso "+n+" de 4";$("back").hidden=n===1;$("next").hidden=n===4;$("complete").hidden=n!==4;status("");if(n===4)review();sections[n-1].querySelector("h1").focus();window.scrollTo(0,0);}
function check(){for(const f of sections[step-1].querySelectorAll("input,textarea,select")){if(!f.reportValidity())return false;if(f.required&&["text","textarea"].includes(f.type)&&!f.value.trim()){status("Completa los campos requeridos.");f.focus();return false;}}return true;}
const val=id=>$(id).value.trim(), yes=id=>$(id).checked;
function review(){const root=$("review");root.replaceChildren();const box=document.createElement("div");box.className="review";const h=document.createElement("h3");h.textContent="Datos de contacto";const dl=document.createElement("dl");for(const [k,v] of [["Nombre",val("nombre")+" "+val("apellido")],["Correo",val("correo")],["Celular",val("cel")],["Contacto de emergencia",val("emNombre")]]){const group=document.createElement("div"),dt=document.createElement("dt"),dd=document.createElement("dd");dt.textContent=k;dd.textContent=v;group.append(dt,dd);dl.append(group);}box.append(h,dl);root.append(box);}
async function validate(){if(!valid||busy)return;busy=true;$("validate").disabled=true;$("access-message").textContent="Verificando tu invitación privada…";status("");
 try{const d=await api("validar");version=d.version;esCesion=d.cesion===true;$("number").textContent=d.numero;$("access").hidden=true;$("profile").hidden=false;show(1);}
 catch(e){$("access-message").textContent="No pudimos abrir tu invitación. Puede estar vencida, utilizada o todavía no habilitada. Solicita un nuevo enlace al organizador.";status(e.message);$("validate").hidden=false;}
 finally{busy=false;$("validate").disabled=false;}
}
$("validate").addEventListener("click",validate);
$("fields").addEventListener("submit",e=>e.preventDefault());
$("next").addEventListener("click",()=>{if(check())show(step+1);});
$("back").addEventListener("click",()=>{if(!busy)show(step-1);});
$("complete").addEventListener("click",async()=>{if(busy||!check())return;
 const perfil={nombre:val("nombre"),apellido:val("apellido"),correo:val("correo"),celular:val("cel"),mayor:yes("mayor"),privacidad:yes("priv"),salud:yes("saludOk"),emergencia:yes("emOk"),marketing:yes("news"),fotos:yes("fotos"),seguro:yes("seguro-si"),experiencia:val("experiencia"),condicion:val("condicion"),padecimientos:val("salud"),alergias:val("alergias"),altura:val("altura")===""?null:Number(val("altura")),peso:val("peso")===""?null:Number(val("peso")),sangre:val("sangre"),contacto_nombre:val("emNombre"),contacto_celular:val("emCel"),version};
 busy=true;$("complete").disabled=true;$("back").disabled=true;status("Guardando tu registro…");
 try{const d=await api("completar",{perfil});if(d.registro_completo!==true)throw Error("No se confirmó el registro.");$("fields").reset();$("review").replaceChildren();$("profile").hidden=true;$("done").hidden=false;$("state").textContent="Completo";$("done-message").textContent="Tu registro se guardó correctamente.";$("done-note").textContent=esCesion?"HILA podrá ver que estás listo para la salida cedida.":"El organizador podrá ver que estás listo para la aventura.";$("done").querySelector("h1").focus();status("");}
 catch(e){status(e.message||"No se pudo guardar. Intenta nuevamente.");}
 finally{busy=false;$("complete").disabled=false;$("back").disabled=false;}
});
if(valid)validate();
})();

