'use strict';
(function(){
  const $=id=>document.getElementById(id);
  const endpoint='/api/hila-registro';
  let token='',busy=false,validated=false;
  const status=s=>{$('status').textContent=s;};
  const setBusy=v=>{busy=v;$('validate').disabled=v;$('complete').disabled=v||!$('ack').checked||!validated;$('token').disabled=v;};
  const view=(id,step)=>{for(const name of ['access','profile','done'])$(name).hidden=name!==id;for(let i=1;i<=3;i++)$('s'+i).classList.toggle('on',i<=step);};
  async function request(accion,value){
    const res=await fetch(endpoint,{method:'POST',mode:'cors',credentials:'omit',cache:'no-store',redirect:'error',
      referrerPolicy:'no-referrer',headers:{'Content-Type':'application/json'},body:JSON.stringify({accion,token:value})});
    const data=await res.json();
    if(!res.ok||data?.ok!==true||data.ambiente!=='prueba'||data.datos_ficticios!==true||
      !Number.isInteger(data.numero)||data.numero<1||data.numero>6)throw Error(res.status===403?'Acceso inválido, vencido o utilizado.':'No se pudo confirmar la operación de prueba.');
    return data;
  }
  if(location.origin!=='https://hila-3xn.pages.dev'){
    status('Abre esta página desde https://hila-3xn.pages.dev/registro-qa.html, no directamente desde el ZIP.');
    $('validate').disabled=true;return;
  }
  const fragment=new URLSearchParams(location.hash.slice(1)).get('token');
  if(fragment&&/^[a-f0-9]{64}$/.test(fragment)){$('token').value=fragment;history.replaceState(null,'',location.pathname);}
  $('validate').addEventListener('click',async()=>{
    if(busy||validated)return;
    const value=$('token').value.trim();if(!/^[a-f0-9]{64}$/.test(value)){status('Introduce un acceso válido de 64 caracteres.');return;}
    setBusy(true);status('');
    try{
      const data=await request('validar',value);token=value;$('token').value='';validated=true;
      $('number').textContent=String(data.numero);$('title').textContent='Participante '+data.numero+' · Tu perfil de aventurero';$('state').textContent='Acceso verificado';view('profile',2);
    }catch(e){status(e instanceof Error?e.message:'No se pudo conectar.');}
    finally{setBusy(false);}
  });
  $('ack').addEventListener('change',()=>{setBusy(busy);});
  $('complete').addEventListener('click',async()=>{
    if(busy||!validated||!$('ack').checked||!token)return;
    setBusy(true);status('');
    try{
      const data=await request('completar',token);if(data.registro_completado!==true)throw Error('Registro no confirmado.');
      token='';validated=false;$('ack').checked=false;$('state').textContent='Completado';view('done',3);
    }catch{status('No se confirmó el resultado. Si hubo un fallo de red, consulta el estado en Supabase antes de reintentar.');}
    finally{setBusy(false);}
  });
  window.addEventListener('pagehide',()=>{token='';$('token').value='';});
})();
