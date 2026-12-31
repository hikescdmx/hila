// HILA PROD: transactional email dispatcher. Private, server-to-server only.
// @ts-nocheck
const SITE='https://hilasav.mx', PROJECT='https://dcuegwerwfqvyfievtcy.supabase.co';
const FROM='HILA · Sal a vivirlo <aventuras@hilasav.mx>';
const UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const TOKEN=/^[a-f0-9]{64}$/;
const enc=new TextEncoder();
const escapeHtml=s=>String(s).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;').replace(/'/g,'&#39;');
const reply=(status,data)=>new Response(JSON.stringify(data),{status,headers:{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store','X-Content-Type-Options':'nosniff'}});
const fail=(status,error)=>reply(status,{ok:false,ambiente:'produccion',error});
async function same(a,b){const hash=async v=>new Uint8Array(await crypto.subtle.digest('SHA-256',enc.encode(v)));const x=await hash(a),y=await hash(b);let d=0;for(let i=0;i<x.length;i++)d|=x[i]^y[i];return d===0;}
const emailOK=v=>typeof v==='string'&&v.length<=254&&/^[^\s@,;<>]+@[^\s@,;<>]+\.[^\s@,;<>]+$/.test(v)&&!/\.(test|invalid|example)$|@example\.(com|net|org)$/i.test(v);
function validEvent(e){
 return e?.ok===true&&e.ambiente==='produccion'&&UUID.test(e.evento_id||'')&&UUID.test(e.reserva_id||'')&&emailOK(e.destinatario)&&
 ['compra_confirmada','registro_individual','grupo_listo'].includes(e.tipo)&&Number.isInteger(e.cantidad)&&e.cantidad>=1&&e.cantidad<=6&&Number.isInteger(e.numero)&&
 (e.tipo==='registro_individual'?e.numero>=1&&e.numero<=e.cantidad:e.numero===0)&&Number.isInteger(e.total_centavos)&&e.total_centavos>0&&
 Array.isArray(e.experiencias)&&e.experiencias.length>=1&&e.experiencias.length<=4&&e.experiencias.every(x=>typeof x==='string'&&x.length>=1&&x.length<=150)&&
 (e.tipo==='compra_confirmada'?typeof e.token_organizador==='string'&&TOKEN.test(e.token_organizador):e.token_organizador===null);
}
function render(e,link,prueba=false){
 const purchase=e.tipo==='compra_confirmada', individual=e.tipo==='registro_individual', group=e.tipo==='grupo_listo';
 const money=new Intl.NumberFormat('es-MX',{minimumFractionDigits:2,maximumFractionDigits:2}).format(e.total_centavos/100);
 const c={
  compra_confirmada:{subject:'Tu próxima aventura empieza aquí',pre:'Reserva confirmada. Reúne a tu grupo y prepara la salida.',label:'RESERVA CONFIRMADA',title:'Tu próxima aventura empieza aquí.',hero:'hero-nubes-poster-v2.jpg',alt:'Atardecer entre montañas',surface:'#F8F4EA',ink:'#122A35',accent:'#294CB5',button:'#294CB5',cta:'Ir a Mi aventura'},
  registro_individual:{subject:'Ya eres parte de la aventura',pre:'Tu registro está completo. Nos vemos afuera.',label:'REGISTRO COMPLETADO',title:'Ya eres parte de la aventura.',hero:'q1-cumbre.jpg',alt:'Paisaje de montaña',surface:'#A4492D',ink:'#FFF9EF',accent:'#FFF9EF',button:'#A4492D',cta:'Explorar HILA'},
  grupo_listo:{subject:'El equipo está listo. ¡Nos vemos afuera!',pre:'Todos los registros de tu grupo están completos.',label:'GRUPO COMPLETO',title:'El equipo está listo.',hero:'form-cumbre.jpg',alt:'Personas viendo el atardecer desde una cumbre',surface:'#122A35',ink:'#FFF9EF',accent:'#E7B961',button:'#294CB5',cta:'Explorar HILA'}
 }[e.tipo];
 if(prueba)c.cta='Explorar HILA';
 if(purchase&&e.experiencias.length===1){
  const n=e.experiencias[0].toLowerCase();
  if(n.includes('ferrata')){c.hero='vf1.jpg';c.alt='Grupo avanzando por una vía ferrata';}
  else if(n.includes('colima')){c.hero='col1.jpg';c.alt='Nevado de Colima';}
  else if(n.includes('rapel')||n.includes('rappel')){c.hero='rap1.jpg';c.alt='Rapel en una pared de roca';}
  else if(n.includes('kayak')){c.hero='kay1.jpg';c.alt='Kayak en Xochimilco';}
 }
 const names=e.experiencias.map(n=>escapeHtml(n)).join('<br>');
 const section=(content)=>'<tr><td style="padding:0 0 22px;">'+content+'</td></tr>';
 const details=purchase?
  '<table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="border-bottom:1px solid #D8D5CB;"><tr><td style="font-size:12px;letter-spacing:1px;color:#455967;font-weight:bold;padding:0 0 10px;">TU RESERVA</td></tr><tr><td style="font-size:22px;line-height:1.3;font-weight:bold;color:#122A35;padding:0 0 8px;">'+names+'</td></tr><tr><td style="font-size:15px;color:#455967;padding:0 0 14px;">'+e.cantidad+' lugar(es) reservado(s)</td></tr><tr><td style="padding:13px 0 16px;border-top:1px solid #D8D5CB;"><span style="font-size:12px;font-weight:bold;letter-spacing:.7px;color:#455967;">IMPORTE DE LA RESERVA</span><br><span style="font-size:28px;font-weight:bold;color:#122A35;">$'+escapeHtml(money)+' <span style="font-size:14px;">MXN</span></span></td></tr></table>':
 individual?
  '<table role="presentation" width="100%" cellspacing="0" cellpadding="0"><tr><td width="44" style="vertical-align:top;padding:2px 12px 0 0;"><table role="presentation" cellspacing="0" cellpadding="0"><tr><td align="center" valign="middle" width="36" height="36" style="border:2px solid #A4492D;border-radius:24px;font-size:23px;font-weight:bold;color:#A4492D;">&#10003;</td></tr></table></td><td style="font-size:22px;line-height:1.3;font-weight:bold;color:#122A35;">Registro completado<br><span style="font-size:14px;font-weight:normal;color:#455967;">Participante '+e.numero+' · '+e.cantidad+' lugar(es) en el grupo</span></td></tr><tr><td colspan="2" style="padding:18px 0 12px;border-bottom:1px solid #D8D5CB;font-size:15px;line-height:1.5;color:#455967;"><strong style="color:#122A35;">Tu experiencia</strong><br>'+names+'</td></tr></table>':
  '<table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="border-bottom:1px solid #D8D5CB;"><tr><td style="font-size:16px;font-weight:bold;color:#122A35;padding:0 0 10px;">'+e.cantidad+' de '+e.cantidad+' participantes</td><td align="right" style="font-size:23px;font-weight:bold;color:#294CB5;padding:0 0 10px;">100%</td></tr><tr><td colspan="2" height="10" bgcolor="#294CB5" style="font-size:1px;height:10px;border-radius:8px;">&nbsp;</td></tr><tr><td colspan="2" style="font-size:14px;color:#455967;line-height:1.5;padding:13px 0 16px;">'+names+'</td></tr></table>';
 const next=purchase?'<h2 style="font-size:23px;line-height:1.2;margin:0 0 9px;color:#122A35;">El siguiente paso es reunir a tu grupo.</h2><p style="font-size:16px;line-height:1.6;margin:0;color:#455967;">Completa tu registro y comparte una invitación individual con cada acompañante por WhatsApp. En Mi aventura verás el progreso de todos.</p>':individual?'<h2 style="font-size:23px;line-height:1.2;margin:0 0 9px;color:#122A35;">Tu registro está listo. Nos vemos afuera.</h2><p style="font-size:16px;line-height:1.6;margin:0;color:#455967;">Tu organizador podrá ver que terminaste. No necesitas realizar otro pago ni compartir tus datos con tu grupo.</p>':'<h2 style="font-size:26px;line-height:1.2;margin:0 0 9px;color:#122A35;">La aventura se vive mejor juntos.</h2><p style="font-size:16px;line-height:1.6;margin:0;color:#455967;">Todos completaron su registro. Si necesitas consultar tu reserva, abre Mi aventura desde el enlace privado del correo de confirmación de compra.</p>';
 const button='<table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr><td align="center" bgcolor="'+c.button+'" style="border-radius:8px;mso-padding-alt:17px 20px;"><a href="'+escapeHtml(link||SITE)+'" style="display:block;padding:17px 12px;background:'+c.button+';color:#FFFFFF;border-radius:8px;font-family:Arial,Helvetica,sans-serif;text-decoration:none;font-size:17px;font-weight:bold;">'+c.cta+' &nbsp;›</a></td></tr></table>';
 const privacy=link?'<p style="font-size:12px;line-height:1.5;color:#52636A;margin:12px 0 0;">Enlace privado del organizador, válido 30 días desde su emisión. No lo compartas con los participantes.</p>':'';
 const html='<!doctype html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"></head><body style="margin:0;padding:0;background:#EDE9E0;font-family:Arial,Helvetica,sans-serif;color:#122A35;"><div style="display:none!important;visibility:hidden;opacity:0;height:0;width:0;overflow:hidden;">'+c.pre+'</div><table role="presentation" width="100%" cellspacing="0" cellpadding="0" bgcolor="#EDE9E0" style="background:#EDE9E0;"><tr><td align="center" style="padding:16px 10px 28px;"><!--[if mso]><table role="presentation" width="560" align="center"><tr><td><![endif]--><table role="presentation" width="100%" cellspacing="0" cellpadding="0" bgcolor="#F8F4EA" style="max-width:560px;background:#F8F4EA;margin:auto;"><tr><td style="padding:13px 24px;background:#F8F4EA;border-bottom:1px solid #E3DED2;"><table role="presentation" width="100%" cellspacing="0" cellpadding="0"><tr><td><img src="'+SITE+'/hila-email-logo.png" alt="HILA · Sal a vivirlo." width="84" style="display:block;width:84px;height:auto;border:0;color:#153F2C;font-weight:bold;font-size:14px;"></td><td align="right" style="font-size:11px;letter-spacing:1px;color:#455967;">'+(prueba?'PRUEBA DE PRODUCCIÓN':'TU AVENTURA')+'</td></tr></table></td></tr><tr><td bgcolor="'+c.surface+'" style="background:'+c.surface+';padding:34px 26px 30px;"><p style="font-size:12px;line-height:1.4;letter-spacing:2px;font-weight:bold;margin:0 0 16px;color:'+c.accent+';">'+c.label+'</p><h1 style="font-family:Arial,Helvetica,sans-serif;font-size:38px;line-height:1.07;letter-spacing:-1.4px;font-weight:800;margin:0;color:'+c.ink+';">'+c.title+'</h1></td></tr><tr><td bgcolor="#DBD8CE"><img src="'+SITE+'/'+c.hero+'" alt="'+escapeHtml(c.alt)+'" width="560" style="display:block;width:100%;max-width:560px;height:auto;border:0;color:#122A35;"></td></tr><tr><td style="padding:28px 25px 30px;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0">'+section(details)+section(next)+'<tr><td>'+button+privacy+'</td></tr></table></td></tr><tr><td align="center" style="padding:22px 24px 25px;border-top:1px solid #D8D5CB;"><p style="font-size:17px;line-height:1.4;font-weight:bold;color:#122A35;margin:0 0 8px;">HILA · Sal a vivirlo.</p><p style="font-size:11px;line-height:1.55;color:#52636A;margin:0;">'+(prueba?'Vista de prueba: sin reserva ni cargos reales.<br>':'')+'No es un boleto ni comprobante fiscal.</p></td></tr></table><!--[if mso]></td></tr></table><![endif]--></td></tr></table></body></html>';
 const text=(prueba?'VISTA DE PRUEBA: SIN RESERVA NI CARGOS REALES\n':'')+c.title+'\n'+c.label+'\nExperiencias: '+e.experiencias.join(' · ')+'\n'+(purchase?'Lugares: '+e.cantidad+'\nImporte de la reserva: $'+money+' MXN\nCompleta tu registro y comparte invitaciones individuales por WhatsApp.\n':individual?'Participante '+e.numero+' · Registro completado. No necesitas realizar otro pago.\n':'Registros completados: '+e.cantidad+' de '+e.cantidad+'\nAbre Mi aventura desde tu correo de confirmación de compra.\n')+c.cta+': '+(link||SITE)+'\n'+(link?'Enlace privado, válido 30 días desde su emisión. No lo compartas.\n':'')+'HILA · Sal a vivirlo.'+(prueba?' Vista de prueba: sin reserva ni cargos reales.':'')+'';
 return {subject:(prueba?'[PRUEBA HILA] ':'')+c.subject,html,text};
}

async function sendEmail(key,to,email,idempotency){
 try{
  const r=await fetch('https://api.resend.com/emails',{method:'POST',headers:{Authorization:'Bearer '+key,'Content-Type':'application/json','Idempotency-Key':idempotency},body:JSON.stringify({from:FROM,to:[to],...email}),redirect:'error',signal:AbortSignal.timeout(12000)});
  if(!r.ok)return null;
  const d=await r.json();return typeof d.id==='string'&&/^[A-Za-z0-9_-]{1,100}$/.test(d.id)?d.id:null;
 }catch{return null;}
}
Deno.serve(async req=>{
 if(req.method!=='POST')return fail(405,'Método no permitido.');
 const shared=Deno.env.get('HILA_PROD_EDGE_KEY')||'',provided=req.headers.get('x-hila-internal-key')||'';
 if(Deno.env.get('SUPABASE_URL')!==PROJECT||shared.length<40)return fail(503,'Configuración pendiente.');
 const cronKey=Deno.env.get('HILA_PROD_CORREOS_CRON_KEY')||'',cronProvided=req.headers.get('x-hila-correos-cron-key')||'';
 const manual=provided.length>0&&provided.length<=256&&await same(shared,provided);
 const scheduled=cronKey.length>=40&&cronKey!==shared&&cronProvided.length>0&&cronProvided.length<=256&&await same(cronKey,cronProvided);
 if(!manual&&!scheduled)return fail(403,'Acceso no autorizado.');
 let input;
 try{
  if(!req.headers.get('Content-Type')?.toLowerCase().startsWith('application/json'))return fail(415,'Solicitud inválida.');
  const reader=req.body?.getReader();if(!reader)return fail(400,'Solicitud inválida.');
  let n=0,raw='';const dec=new TextDecoder();
  for(;;){const {done,value}=await reader.read();if(done)break;n+=value.byteLength;if(n>512){await reader.cancel();return fail(413,'Solicitud demasiado grande.');}raw+=dec.decode(value,{stream:true});}
  input=JSON.parse(raw+dec.decode());
  if(!input||typeof input!=='object'||Array.isArray(input))return fail(400,'Solicitud inválida.');
 }catch{return fail(400,'Solicitud inválida.');}
 const key=Deno.env.get('RESEND_PROD_API_KEY')||'',keyOK=/^re_[A-Za-z0-9_-]{10,}$/.test(key);
 const to=Deno.env.get('HILA_PROD_RESEND_TEST_TO')||'';
 const ready=Deno.env.get('HILA_PROD_EMAILS_READY')==='true';
 let db='';try{db=JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS')||'{}').default||'';}catch{}
 if(!db.startsWith('sb_secret_'))return fail(503,'Configuración de base pendiente.');
 const rpc=async(name,body)=>{
  const r=await fetch(PROJECT+'/rest/v1/rpc/'+name,{method:'POST',headers:{apikey:db,'Content-Type':'application/json'},body:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(7000)});
  if(!r.ok)throw Error('RPC');return r.json();
 };
 try{
  const count=Object.keys(input).length;
  if(input.accion==='diagnostico_cron'){if(count!==1||!scheduled)return fail(403,'Acceso no autorizado.');return reply(200,{ok:true,ambiente:'produccion',cron_autorizado:true,envio_real:false});}
  if(input.accion==='despachar'?!scheduled:!manual)return fail(403,'Acceso no autorizado.');
  if(input.accion==='diagnostico'&&count===1){
   const d=await rpc('hila_diagnostico_correos_prod',{});
   if(d?.ok!==true||d.ambiente!=='produccion')return fail(502,'Cola no disponible.');
   return reply(200,{ok:true,ambiente:'produccion',clave_configurada:keyOK,destinatario_prueba_configurado:emailOK(to),despacho_habilitado:ready&&d.correos_habilitados===true,pendientes:d.pendientes,aceptados:d.aceptados,revision:d.revision});
  }
  if(input.accion==='prueba'&&count===2&&input.confirmacion==='ENVIAR_PRUEBA'){
   if(!keyOK||!emailOK(to))return fail(503,'Configura clave y destinatario de prueba.');
   const d=await rpc('hila_diagnostico_correos_prod',{});
   if(d?.ok!==true||d.ambiente!=='produccion'||d.correos_habilitados!==false||ready)return fail(409,'La prueba de preapertura requiere despacho cerrado.');
   // Fixed synthetic message: never reads a reservation and never emits a token.
   const sample={tipo:'compra_confirmada',cantidad:2,numero:0,total_centavos:1160000,experiencias:['Vía Ferrata']};
   const email=render(sample,null,true);
   const id=await sendEmail(key,to,email,'hila-prod/prueba-confirmacion/'+new Date().toISOString().slice(0,10));
   return id?reply(200,{ok:true,ambiente:'produccion',prueba_aceptada:true,cobro_real:false,datos_reales:false}):fail(502,'Resend no confirmó la prueba. Revisa el panel antes de repetir.');
  }
  if(input.accion!=='despachar'||count!==1)return fail(400,'Acción inválida.');
  if(!ready)return reply(200,{ok:true,ambiente:'produccion',aceptados_ahora:0,deshabilitado:true});
  if(!keyOK)return fail(503,'Clave de Resend no configurada.');
  const event=await rpc('hila_reclamar_correo_prod',{});
  if(event?.sin_pendientes===true)return reply(200,{ok:true,ambiente:'produccion',aceptados_ahora:0,sin_pendientes:true});
  if(event?.limite===true)return reply(200,{ok:true,ambiente:'produccion',aceptados_ahora:0,limite:true});
  if(event?.deshabilitado===true)return reply(200,{ok:true,ambiente:'produccion',aceptados_ahora:0,deshabilitado:true});
  if(event?.ok!==true)return fail(409,'Despacho bloqueado o evento en revisión.');
  let provider=null;
  if(validEvent(event)){
   const link=event.tipo==='compra_confirmada'?SITE+'/mi-aventura.html#'+event.token_organizador:null;
   provider=await sendEmail(key,event.destinatario,render(event,link),'hila-prod/'+event.evento_id);
  }
  if(!UUID.test(event.evento_id||''))return fail(502,'Evento no válido; revisar cola.');
  const done=await rpc('hila_finalizar_correo_prod',{p_evento_id:event.evento_id,p_aceptado:!!provider,p_proveedor_id:provider});
  if(done?.ok!==true)return fail(502,'No se pudo finalizar; revisar cola antes de repetir.');
  return reply(200,{ok:true,ambiente:'produccion',aceptados_ahora:provider?1:0,revision_ahora:provider?0:1});
 }catch{return fail(502,'No se pudo confirmar el estado; revisar cola antes de repetir.');}
});
