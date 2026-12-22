/* HILA Checkout V2: prototipo local sin backend ni cobros.
   Únicamente estados de prueba. No persiste ni transmite datos personales. */
(function(){
  'use strict';
  var EXPS={
    vf:{n:'Hike + vía ferrata',p:'Mineral del Chico, Hidalgo',d:'2–3 abr 2027',price:5800,img:'vf1.jpg',page:'via-ferrata.html'},
    col:{n:'Nevado de Colima',p:'Jalisco',d:'9–10 abr 2027',price:5100,img:'col1.jpg',page:'nevado-de-colima.html'},
    rap:{n:'Rapel en Corral de Piedra',p:'Amanalco, Edomex',d:'23–24 abr 2027',price:4300,img:'rap1.jpg',page:'rapel-corral-de-piedra.html'},
    kay:{n:'Kayak al amanecer',p:'Xochimilco, CDMX',d:'1 may 2027',price:1000,img:'kay1.jpg',page:'kayak-xochimilco.html'}
  };
  var ORDER=['vf','col','rap','kay'],DISC={2:5,3:8,4:10};
  var $=function(id){return document.getElementById(id);};
  var qs=new URLSearchParams(location.search);
  var selection=ORDER.filter(function(k){return (qs.get('exp')||'').split(',').includes(k);});
  var qty=Number(qs.get('p')); if(!Number.isInteger(qty)||qty<1||qty>6)qty=1;
  var state={selected:selection,qty:qty,stage:1,status:'none',payment:null,completed:[],active:null};
  var fmt=function(n){return new Intl.NumberFormat('es-MX',{style:'currency',currency:'MXN',maximumFractionDigits:2,minimumFractionDigits:0}).format(n);};
  var fields=['nombre','apellido','cel','correo','mayor','seguro','experiencia','condicion','salud','alergias','altura','peso','sangre','emNombre','emCel','priv','saludOk','news','fotos'];
  // Preview never dispatches GA4 purchase or collects customer data. Debug events contain only counts/status.
  function event(name, data){console.debug('[HILA demo]',name,data||{});}
  function show(id,visible){$(id).classList.toggle('hide',!visible);}
  function err(id,msg){var el=$(id);el.textContent=msg||'';el.style.display=msg?'block':'none';return !msg;}
  function calc(){
    var keys=state.selected.slice(),subtotal=keys.reduce(function(sum,k){return sum+EXPS[k].price;},0)*state.qty;
    var percent=DISC[keys.length]||0,discount=Math.round(subtotal*percent)/100;
    return {keys:keys,qty:state.qty,subtotal:subtotal,percent:percent,discount:discount,total:subtotal-discount};
  }
  function order(){return state.payment||calc();}
  function summary(c){
    if(!c.keys.length)return '<div class="demo-secondary">Elige una experiencia para calcular tu total.</div>';
    return c.keys.map(function(k){var x=EXPS[k];return '<div class="l"><span>'+x.n+' × '+c.qty+'</span><strong>'+fmt(x.price*c.qty)+'</strong></div>';}).join('')+
      '<div class="l"><span>Subtotal</span><span>'+fmt(c.subtotal)+'</span></div>'+
      (c.percent?'<div class="l" style="color:#1F6B45"><span>Descuento por '+c.keys.length+' salidas ('+c.percent+'%)</span><strong>−'+fmt(c.discount)+'</strong></div>':'')+
      '<div class="l" style="border-top:1px solid #EBEBEB;margin-top:8px;padding-top:10px"><strong>Total a pagar</strong><span class="tot">'+fmt(c.total)+' MXN</span></div>';
  }
  function updateSummary(){
    var c=order();['sum1','sum2','sum3','sum5'].forEach(function(id){$(id).innerHTML=summary(c);});
    $('requirements').innerHTML=state.selected.map(function(k){return '<li><a href="'+EXPS[k].page+'" target="_blank" rel="noopener">'+EXPS[k].n+' · requisitos y dificultad</a></li>';}).join('');
    $('mp-tot').textContent=fmt(c.total)+' MXN';
    $('next-checkout').disabled=!state.selected.length;
  }
  function photos(){
    var ks=state.selected,box=$('photo');
    box.className='photo n'+Math.max(1,ks.length);
    box.innerHTML=ks.length?(ks.length>1?'<div class="plan-tag">Tu plan · '+ks.length+' experiencias</div>':'')+ks.map(function(k){var x=EXPS[k];return '<div class="ph"><img src="'+x.img+'" alt="'+x.n+'"><div class="lab">'+x.n+' <span>· '+x.d+'</span></div></div>';}).join(''):'<div class="ph"><img src="band.jpg" alt=""></div>';
  }
  function renderChoices(){
    $('exps').innerHTML=ORDER.map(function(k){
      var x=EXPS[k],on=state.selected.includes(k);
      return '<label class="exp'+(on?' on':'')+'"><input type="checkbox" data-k="'+k+'" '+(on?'checked':'')+'><img src="'+x.img+'" alt=""><span style="flex:1"><b style="display:block">'+x.n+'</b><span style="color:#6A6A6A;font-size:14px">'+x.d+' · '+fmt(x.price)+' por persona</span></span></label><a class="exp-detail" style="display:block;text-align:right;font-size:13px;margin:4px 8px 0" href="'+x.page+'" target="_blank" rel="noopener">Ver detalles y requisitos</a>';
    }).join('')+'<p class="pk">Descuento por salidas: 5% con 2, 8% con 3, 10% con 4.</p>';
    $('personas').value=String(state.qty);
    $('exps').querySelectorAll('input[data-k]').forEach(function(el){el.addEventListener('change',function(){
      if(state.status==='approved'||state.status==='pending')return;
      state.selected=ORDER.filter(function(k){return !!$('exps').querySelector('[data-k="'+k+'"]').checked;});
      $('exps').querySelectorAll('input[data-k]').forEach(function(i){i.closest('label').classList.toggle('on',i.checked);});
      err('err1','');photos();updateSummary();
    });});
  }
  // Confetti from both sides: a single brief burst, no canvas or external library.
  var celebrationTimer, lastCompleted=null;
  function clearCelebration(){
    window.clearTimeout(celebrationTimer);$('celebration-fx').innerHTML='';
  }
  function celebrate(){
    clearCelebration();
    if(window.matchMedia&&window.matchMedia('(prefers-reduced-motion: reduce)').matches)return;
    var colors=['#2E7D4F','#F0B951','#D97D59','#A8C99B','#F7EAC9','#153F2C'];
    var pieces=Array.from({length:56},function(_,i){
      var side=i%2===0?1:-1, distance=12+Math.random()*40, rise=17+Math.random()*24;
      var w=5+Math.random()*7, duration=1.8+Math.random()*.75;
      return '<i style="--origin:'+(side===1?3:97)+'%;--start:'+(44+Math.random()*20)+'%;--peak-x:'+(side*distance*.7).toFixed(1)+'vw;--peak-y:-'+rise.toFixed(1)+'vh;--end-x:'+(side*distance).toFixed(1)+'vw;--end-y:'+(48+Math.random()*22).toFixed(1)+'vh;--w:'+w.toFixed(1)+'px;--h:'+(i%3===0?w:w*1.7).toFixed(1)+'px;--radius:'+(i%3===0?'50%':'2px')+';--color:'+colors[i%colors.length]+';--turn:'+(side*(140+i*7))+'deg;--spin:'+(side*(400+i*13))+'deg;--delay:'+(Math.random()*.25).toFixed(2)+'s;--duration:'+duration.toFixed(2)+'s"></i>';
    }).join('');
    $('celebration-fx').innerHTML=pieces;
    celebrationTimer=window.setTimeout(clearCelebration,3000);
  }
  function go(n, focus){
    if(n>=4&&state.status!=='approved')return;
    if(n===5&&state.completed.length!==state.qty)return;
    clearCelebration();state.stage=n;$('flow').dataset.stage=String(n);
    document.querySelectorAll('[data-step]').forEach(function(section){section.classList.toggle('hide',Number(section.dataset.step)!==n);});
    document.querySelectorAll('.steps span').forEach(function(el,i){el.classList.toggle('on',i<n);});
    updateSummary();if(n===4)renderParticipants();
    event('stage_view',{stage:n,status:state.status});
    if(focus!==false){var h=document.querySelector('[data-step="'+n+'"] h1');h.focus({preventScroll:true});window.scrollTo(0,0);}
  }
  $('card').addEventListener('submit',function(e){e.preventDefault();});
  $('personas').addEventListener('change',function(){if(state.status==='approved'||state.status==='pending')return;state.qty=Number(this.value);updateSummary();});
  $('next-checkout').addEventListener('click',function(){
    if(!state.selected.length){err('err1','Elige una experiencia.');return;}
    go(2);
  });
  $('edit-plan').addEventListener('click',function(){if(state.status!=='approved'&&state.status!=='pending')go(1);});
  function validEmail(value){return /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(value)&&/(?:@[^@]+\.test|@example\.(?:com|org|net))$/i.test(value);}
  function checkCheckout(){
    if(!state.selected.length)return 'Elige una experiencia.';
    if(!validEmail($('buyer-email').value.trim()))return 'Usa un correo ficticio, por ejemplo cliente@example.test.';
    if(!$('eligibility').checked)return 'Confirma que todos cumplen los requisitos de participación.';
    if(!$('buyer-terms').checked||!$('buyer-privacy').checked)return 'Revisa y acepta las condiciones y el aviso de privacidad.';
    return '';
  }
  var priorFocus;
  function openSimulator(){priorFocus=document.activeElement;$('mp').classList.add('on');$('card').inert=true;$('mp').querySelector('[data-payment]').focus();}
  function closeSimulator(){$('mp').classList.remove('on');$('card').inert=false;if(priorFocus)priorFocus.focus();}
  $('pay').addEventListener('click',function(){
    if(state.status==='approved'||state.status==='pending')return;
    var msg=checkCheckout();if(!err('err2',msg))return;
    openSimulator();event('checkout_demo',{items:state.selected.length,quantity:state.qty});
  });
  $('mp-no').addEventListener('click',closeSimulator);
  $('mp').addEventListener('click',function(e){if(e.target===$('mp'))closeSimulator();});
  document.addEventListener('keydown',function(e){
    if(!$('mp').classList.contains('on'))return;
    if(e.key==='Escape'){e.preventDefault();closeSimulator();}
    if(e.key==='Tab'){
      var focusables=Array.from($('mp').querySelectorAll('button')),first=focusables[0],last=focusables[focusables.length-1];
      if(e.shiftKey&&document.activeElement===first){e.preventDefault();last.focus();}
      else if(!e.shiftKey&&document.activeElement===last){e.preventDefault();first.focus();}
    }
  });
  function setPayment(status){
    if(state.status==='approved')return;
    if(!state.payment)state.payment=calc();
    state.status=status;
    $('buyer-email').value=''; // Descartar la entrada de prueba.
    closeSimulator();
    var title,statusMsg,help;
    if(status==='approved'){
      title='¡Pago de prueba aprobado!';statusMsg='¡Un paso más cerca de tu aventura! Ahora cada participante debe completar su registro.';help='Simulación: no se ha cobrado ni enviado ningún correo. En producción se verificará el pago en el servidor.';
    }else if(status==='pending'){
      title='Tu pago de prueba está pendiente';statusMsg='Todavía no se confirma la compra. El formulario permanece bloqueado hasta que el estado sea aprobado.';help='En producción, el servidor recibirá una actualización verificada de Mercado Pago.';
    }else{
      title='El pago de prueba no se completó';statusMsg='Puedes volver al checkout y reintentar. Tu selección de experiencias se mantiene.';help='No se ha realizado ningún cargo.';
    }
    $('pay-title').textContent=title;$('pay-status').textContent=statusMsg;$('pay-status').dataset.status=status;$('payment-help').textContent=help;
    show('after-payment',status==='approved');show('retry-payment',status==='rejected');show('review-payment',status==='pending');
    show('payment-celebration',status==='approved');
    event('payment_demo',{status:status});go(3);if(status==='approved')celebrate();
  }
  $('mp').querySelectorAll('[data-payment]').forEach(function(btn){btn.addEventListener('click',function(){setPayment(btn.dataset.payment);});});
  $('retry-payment').addEventListener('click',function(){if(state.status==='rejected'){state.payment=null;state.status='none';go(2);}});
  $('review-payment').addEventListener('click',function(){if(state.status==='pending')openSimulator();});
  $('after-payment').addEventListener('click',function(){if(state.status==='approved')go(4);});
  function clearParticipant(){
    fields.forEach(function(id){var el=$(id);if(el.type==='checkbox')el.checked=false;else el.value='';});err('err4','');
  }
  function renderParticipants(){
    $('participant-progress').textContent=state.completed.length+' de '+state.qty+' participantes completaron su registro de prueba.';
    $('participant-meter-fill').style.width=(100*state.completed.length/state.qty)+'%';
    $('participant-list').innerHTML=Array.from({length:state.qty},function(_,i){
      var done=state.completed.includes(i);return '<div class="participant" data-done="'+done+'" data-new="'+(i===lastCompleted)+'"><div class="p-info"><b>Participante '+(i+1)+'</b><small>'+(done?'Registro de prueba completado':'Formulario individual pendiente')+'</small></div><button type="button" data-participant="'+i+'" '+(done?'disabled':'')+'>'+(done?'Completado ✓':'Probar formulario')+'</button></div>';
    }).join('');
    lastCompleted=null;
    $('participant-list').querySelectorAll('[data-participant]').forEach(function(btn){btn.addEventListener('click',function(){openParticipant(Number(btn.dataset.participant));});});
    $('finish').disabled=state.completed.length!==state.qty;
  }
  function openParticipant(i){
    if(state.status!=='approved'||!Number.isInteger(i)||i<0||i>=state.qty||state.completed.includes(i))return;
    clearParticipant();state.active=i;show('participant-form',true);$('participant-title').textContent='Participante '+(i+1)+' · Tu perfil de aventurero';$('participant-title').focus();event('participant_form_demo',{slot:i+1});
  }
  function closeParticipant(){clearParticipant();state.active=null;show('participant-form',false);renderParticipants();document.querySelector('[data-step="4"] h1').focus({preventScroll:true});}
  $('close-participant').addEventListener('click',closeParticipant);
  $('fill-demo').addEventListener('click',function(){
    if(state.active===null)return;
    var v={nombre:'Aventurero '+(state.active+1),apellido:'De prueba',cel:'5500000000',correo:'participante'+(state.active+1)+'@example.test',seguro:'No',experiencia:'Primera vez',condicion:'Buena',salud:'Ninguno (dato ficticio)',alergias:'Ninguna (dato ficticio)',altura:'170',peso:'65',sangre:'No sé',emNombre:'Contacto ficticio',emCel:'5500000001'};
    Object.keys(v).forEach(function(id){$(id).value=v[id];});
  });
  function digits(value){return value.replace(/\D/g,'');}
  function validateParticipant(){
    if(!['nombre','apellido','cel','correo','seguro','experiencia','condicion','salud','emNombre','emCel','altura','peso'].every(function(id){return $(id).value.trim();}))return 'Completa los campos obligatorios con datos ficticios.';
    if(!validEmail($('correo').value.trim()))return 'Usa un correo ficticio como participante@example.test.';
    if(digits($('cel').value).length!==10||digits($('emCel').value).length!==10||digits($('cel').value)===digits($('emCel').value))return 'Escribe dos teléfonos ficticios distintos de 10 dígitos.';
    if(!/^\d{3}$/.test($('altura').value)||Number($('altura').value)<120||Number($('altura').value)>220||!/^\d{2,3}$/.test($('peso').value)||Number($('peso').value)<35||Number($('peso').value)>200)return 'Revisa el formato de estatura y peso de prueba.';
    if(!$('mayor').checked||!$('priv').checked||!$('saludOk').checked)return 'Confirma mayoría de edad, aviso de privacidad y consentimiento individual de prueba.';
    return '';
  }
  $('save-participant').addEventListener('click',function(){
    if(state.status!=='approved'||state.active===null||state.completed.includes(state.active))return;
    if(!err('err4',validateParticipant()))return;
    lastCompleted=state.active;state.completed.push(state.active);event('participant_demo_completed',{completed:state.completed.length});closeParticipant();
  });
  $('finish').addEventListener('click',function(){
    if(state.status!=='approved'||state.completed.length!==state.qty)return;
    $('complete-text').textContent='Simulaste el registro de '+state.qty+' participante'+(state.qty===1?'':'s')+'. En una reserva real cada uno recibiría sus siguientes pasos por correo.';
    go(5);
  });
  $('restart').addEventListener('click',function(){location.href='reservar.html';});
  renderChoices();photos();updateSummary();go(qs.get('checkout')==='1'&&state.selected.length?2:1,false);
})();
