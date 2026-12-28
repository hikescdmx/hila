/* HILA web registration QA. The only network payload is an action and a one-time token.
   Demo values stay local. A valid invite submits only allowlisted QA choices, never free-text personal data. */
'use strict';
(function(){
 const $=id=>document.getElementById(id),form=$('fields'),endpoint='/api/hila-registro';
 const validToken=/^[a-f0-9]{64}$/,demo=new URLSearchParams(location.search).get('demo')==='1'&&!location.hash;
 let token='',number=null,step=1,busy=false,validated=false,finished=false,generation=0;
 const status=s=>{$('status').textContent=s;};
 const val=id=>$(id).value.trim(), checked=id=>$(id).checked;
 function focus(section){const h=section.querySelector('h1');if(h){h.focus({preventScroll:true});window.scrollTo(0,0);}}
 function display(id){for(const name of ['access','profile','done'])$(name).hidden=name!==id;}
 function setBusy(v){busy=v;for(const id of ['validate','next','back','complete','token','fill-demo'])$(id).disabled=v;for(const field of form.querySelectorAll('input,select,textarea'))field.disabled=v;}
 function node(tag,text){const el=document.createElement(tag);if(text!==undefined)el.textContent=text;return el;}
 function review(){
  const root=$('review');root.replaceChildren();
  const groups=[
   ['Datos personales',[['Nombre',val('nombre')+' '+val('apellido')],['Correo',val('correo')],['Celular',val('cel')]]],
   ['Ficha de salud',[['Seguro médico',checked('seguro-si')?'Sí':'No'],['Experiencia',val('experiencia')],['Condición física',val('condicion')],['Estatura',val('altura')+' cm'],['Peso',val('peso')+' kg'],['Tipo de sangre',val('sangre')],['Padecimientos',val('salud')],['Alergias',val('alergias')]]],
   ['Contacto de emergencia',[['Nombre',val('emNombre')],['Celular',val('emCel')]]]
  ];
  for(const [title,rows] of groups){const box=node('div');box.className='review';box.append(node('h3',title));const dl=node('dl');for(const [label,value] of rows){const row=node('div');row.append(node('dt',label),node('dd',value));dl.append(row);}box.append(dl);root.append(box);}
 }
 function show(n,move=true){
  step=n;status('');
  const section=form.querySelector('[data-section="'+step+'"]');
  form.querySelectorAll('[data-section]').forEach(el=>el.hidden=el!==section);
  for(let i=1;i<=4;i++)$('s'+i).classList.toggle('on',i<=step);
  $('kicker').textContent='Paso '+step+' de 4 · '+['Tus datos','Ficha de salud','Emergencia','Confirmación'][step-1];
  $('back').hidden=step===1;$('next').hidden=step===4;$('complete').hidden=step!==4;
  if(step===4)review();
  if(move)focus(section);
 }
 function fieldsValid(n){
  const section=form.querySelector('[data-section="'+n+'"]');
  const controls=[...section.querySelectorAll('input,select,textarea')];
  for(const el of controls)el.setCustomValidity('');
  for(const el of controls){
   if(el.required&&['text','textarea'].includes(el.type)&&!el.value.trim())el.setCustomValidity('Completa este campo con datos ficticios.');
   if(el.id==='correo'&&el.value&&!/^[^@\s]+@(?:[^@\s]+\.test|example\.(?:com|org|net))$/i.test(el.value.trim()))el.setCustomValidity('Utiliza un correo ficticio con dominio .test o example.com.');
   if(['altura','peso'].includes(el.id)&&el.value&&Number(el.value)<=0)el.setCustomValidity('Introduce un valor de ejemplo mayor a cero.');
  }
  const invalid=controls.find(el=>!el.checkValidity());
  if(invalid){if(step!==n)show(n);invalid.reportValidity();status('Revisa los campos marcados antes de continuar.');return false;}
  return true;
 }
 function selectOnly(id,options){
  const old=$(id),el=node('select');el.id=id;el.required=true;
  for(const [value,label] of options){const option=node('option',label);option.value=value;el.append(option);}
  old.replaceWith(el);return el;
 }
 function applyModel(){
  const second=$('qa-model').value==='explorador_qa';
  const values={nombre:second?'Explorador QA':'Aventurero QA',apellido:'Prueba ficticia',correo:second?'explorador@example.test':'participante@example.test',cel:second?'0000000002':'0000000000',emNombre:second?'Contacto ficticio QA 2':'Contacto ficticio QA',emCel:second?'0000000003':'0000000001'};
  for(const [id,value] of Object.entries(values)){$(id).value=value;$(id).readOnly=true;}
 }
 function configureLive(){
  if($('qa-model'))return;
  const label=node('label','Perfil ficticio para la prueba');label.className='field';
  const select=node('select');select.id='qa-model';
  for(const [value,text] of [['aventurero_qa','Aventurero QA'],['explorador_qa','Explorador QA']]){const option=node('option',text);option.value=value;select.append(option);}
  label.append(select);$('fill-demo').after(label);select.addEventListener('change',applyModel);applyModel();
  selectOnly('altura',[['','Selecciona un ejemplo'],['160','160 cm'],['170','170 cm'],['180','180 cm']]);
  selectOnly('peso',[['','Selecciona un ejemplo'],['55','55 kg'],['65','65 kg'],['75','75 kg']]);
  selectOnly('salud',[['','Selecciona un ejemplo'],['Ninguno (ficticio QA)','Ninguno (ficticio QA)'],['Ejemplo de padecimiento ficticio QA','Ejemplo de padecimiento ficticio QA']]);
  selectOnly('alergias',[['','Selecciona un ejemplo'],['Ninguna (ficticia QA)','Ninguna (ficticia QA)'],['Ejemplo de alergia ficticia QA','Ejemplo de alergia ficticia QA']]);
  $('qa-notice').textContent='Registro de prueba conectado. Solo puedes elegir perfiles y respuestas ficticias del catálogo QA. Se guardarán en Supabase vinculados a tu lugar reservado; no se aceptan datos reales.';
  $('ack-text').textContent='Confirmo que las respuestas son ficticias y que se guardarán como registro de prueba, sin consentimiento real.';
 }
 function payload(){
  const exp={'Primera vez':'primera_vez','Alguna vez':'alguna_vez','Seguido':'seguido'};
  const cond={'Básica':'basica','Regular':'regular','Buena':'buena','Muy buena':'muy_buena'};
  return {perfil:val('qa-model'),seguro:checked('seguro-si'),experiencia:exp[val('experiencia')],condicion:cond[val('condicion')],altura:Number(val('altura')),peso:Number(val('peso')),
    sangre:val('sangre')==='No sé'?'desconocido':val('sangre').replace('−','-'),padecimientos:val('salud')==='Ninguno (ficticio QA)'?'ninguno':'ejemplo_qa',
    alergias:val('alergias')==='Ninguna (ficticia QA)'?'ninguna':'ejemplo_qa',mayor:checked('mayor'),privacidad:checked('priv'),salud:checked('saludOk'),emergencia:checked('emOk'),ack:checked('ack'),marketing:checked('news'),fotos:checked('fotos')};
 }
 async function request(accion,value,perfil){
  const res=await fetch(endpoint,{method:'POST',mode:'same-origin',credentials:'omit',cache:'no-store',redirect:'error',referrerPolicy:'no-referrer',headers:{'Content-Type':'application/json'},body:JSON.stringify({accion,token:value,...(perfil?{perfil}:{})})});
  const d=await res.json();
  if(!res.ok||d?.ok!==true||d.ambiente!=='prueba'||d.datos_ficticios!==true||!Number.isInteger(d.numero)||d.numero<1||d.numero>6)throw Error(res.status===403?'Este acceso es inválido, venció o ya fue utilizado. Pide una nueva invitación al organizador.':'No se pudo confirmar la operación de prueba.');
  return d;
 }
 function start(n){
  validated=true;number=n;if(!demo)configureLive();$('number').textContent=demo?'Ejemplo':String(n);$('state').textContent=demo?'Vista de diseño':'Acceso verificado';display('profile');show(1);
 }
 async function validate(){
  if(busy||validated||finished)return;
  const value=val('token');if(!validToken.test(value)){status('Introduce un acceso válido de 64 caracteres.');return;}
  const g=++generation;setBusy(true);status('Verificando acceso…');
  try{
   const d=await request('validar',value);
   if(g!==generation)return;
   token=value;$('token').value='';start(d.numero);
  }catch(e){if(g===generation)status(e.message||'No se pudo conectar.');}
  finally{if(g===generation)setBusy(false);}
 }
 function fill(){
  const values={nombre:'Aventurero QA',apellido:'Prueba ficticia',correo:'participante@example.test',cel:'0000000000',experiencia:'Primera vez',condicion:'Buena',altura:'170',peso:'65',sangre:'No sé',salud:'Ficticio QA',alergias:'Ficticio QA',emNombre:'Contacto ficticio QA',emCel:'0000000001'};
  for(const [id,value] of Object.entries(values))$(id).value=value;
  if(!demo){applyModel();$('salud').value='Ninguno (ficticio QA)';$('alergias').value='Ninguna (ficticia QA)';}
  $('seguro-no').checked=true;
  status('Datos de ejemplo preparados. Revisa cada paso y confirma las casillas manualmente.');
 }
 function done(){
  finished=true;validated=false;token='';form.reset();$('review').replaceChildren();display('done');$('state').textContent=demo?'Diseño completado':'Completado';
  $('done-message').textContent=demo?'Terminaste la vista interactiva del formulario.':'Tu registro de prueba se confirmó y el organizador verá el progreso actualizado.';
  $('done-note').textContent=demo?'No se enviaron datos a Supabase ni se modificó ninguna reserva.':'Se guardaron las respuestas ficticias seleccionadas en este registro. Este enlace individual ya se utilizó.';
  $('restart').hidden=!demo;status('');focus($('done'));
 }
 form.addEventListener('submit',e=>e.preventDefault());
 form.addEventListener('input',e=>{if(e.target.setCustomValidity)e.target.setCustomValidity('');status('');});
 $('fill-demo').addEventListener('click',fill);
 $('next').addEventListener('click',()=>{if(!busy&&validated&&step<4&&fieldsValid(step))show(step+1);});
 $('back').addEventListener('click',()=>{if(!busy&&validated&&step>1)show(step-1);});
 $('validate').addEventListener('click',validate);
 $('complete').addEventListener('click',async()=>{
  if(busy||!validated||finished||step!==4||(!demo&&!token))return;
  for(let i=1;i<=4;i++)if(!fieldsValid(i))return;
  if(demo){done();return;}
  const g=++generation;setBusy(true);status('');
  try{
   const d=await request('completar_perfil',token,payload());
   if(g!==generation)return;
   if(d.registro_completado!==true||d.perfil_qa_guardado!==true||d.numero!==number)throw Error();
   done();
  }catch(e){if(g===generation)status('No se confirmó el resultado. Consulta el progreso con tu organizador antes de volver a intentarlo.');}
  finally{if(g===generation)setBusy(false);}
 });
 $('restart').addEventListener('click',()=>{if(demo&&!busy){finished=false;form.reset();start(1);}});
 window.addEventListener('pagehide',()=>{generation++;token='';validated=false;$('token').value='';form.reset();$('review').replaceChildren();});
 window.addEventListener('pageshow',e=>{if(e.persisted)location.reload();});
 if(location.origin!=='https://hila-3xn.pages.dev'){status('Abre esta página en el ambiente publicado de HILA.');$('validate').disabled=true;return;}
 if(demo){start(1);return;}
 const fragment=new URLSearchParams(location.hash.slice(1)).get('token');
 if(location.hash)history.replaceState(null,'',location.pathname);
 if(fragment&&validToken.test(fragment)){$('token').value=fragment;validate();}
})();
