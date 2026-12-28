// HILA-dev QA only. No arbitrary recipient, HTML, subject, or external URL.
const SITE='https://hila-3xn.pages.dev', PROJECT='https://unzkrabfiwbwovsjsbyj.supabase.co';
const UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const enc=new TextEncoder();
const escapeHtml=s=>String(s).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;').replace(/'/g,'&#39;');
const reply=(status,data)=>new Response(JSON.stringify(data),{status,headers:{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store'}});
const fail=(status,error)=>reply(status,{ok:false,error});
async function same(a,b){const hash=async (v)=>new Uint8Array(await crypto.subtle.digest('SHA-256',enc.encode(v)));const x=await hash(a),y=await hash(b);let d=0;for(let i=0;i<x.length;i++)d|=x[i]^y[i];return d===0;}
async function organizerLink(id,secret){
 const exp=Math.floor(Date.now()/1000)+7*86400;
 const k=await crypto.subtle.importKey('raw',enc.encode(secret),{name:'HMAC',hash:'SHA-256'},false,['sign']);
 const sig=Array.from(new Uint8Array(await crypto.subtle.sign('HMAC',k,enc.encode('HILA:organizer:qa:v1:'+id+':'+exp))),b=>b.toString(16).padStart(2,'0')).join('');
 const u=new URL('/mi-aventura.html',SITE);u.hash=new URLSearchParams({acceso:id+'.'+exp+'.'+sig}).toString();return u.href;
}
function validEvent(e,id){
 return e?.ok===true&&e.ambiente==='prueba'&&UUID.test(e.evento_id||'')&&e.reserva_id===id&&
 ['compra_confirmada','registro_individual','grupo_listo'].includes(e.tipo)&&Number.isInteger(e.cantidad)&&e.cantidad>=1&&e.cantidad<=6&&Number.isInteger(e.numero)&&
 (e.tipo==='registro_individual'?e.numero>=1&&e.numero<=e.cantidad:e.numero===0)&&Number.isInteger(e.total_centavos)&&e.total_centavos>0&&
 Array.isArray(e.experiencias)&&e.experiencias.length>=1&&e.experiencias.length<=4&&e.experiencias.every(x=>typeof x==='string'&&x.length>=1&&x.length<=150);
}
function render(e,link){
 const purchase=e.tipo==='compra_confirmada', individual=e.tipo==='registro_individual', group=e.tipo==='grupo_listo';
 const money=new Intl.NumberFormat('es-MX',{minimumFractionDigits:2,maximumFractionDigits:2}).format(e.total_centavos/100);
 const c={
  compra_confirmada:{subject:'Tu próxima aventura empieza aquí',pre:'Reserva confirmada. Reúne a tu grupo y prepara la salida.',label:'RESERVA CONFIRMADA',title:'Tu próxima aventura empieza aquí.',hero:'hero-nubes-poster-v2.jpg',alt:'Atardecer entre montañas',surface:'#F8F4EA',ink:'#122A35',accent:'#294CB5',button:'#294CB5',cta:'Ir a Mi aventura'},
  registro_individual:{subject:'Ya eres parte de la aventura',pre:'Tu registro está completo. Nos vemos afuera.',label:'REGISTRO COMPLETADO',title:'Ya eres parte de la aventura.',hero:'q1-cumbre.jpg',alt:'Paisaje de montaña',surface:'#A4492D',ink:'#FFF9EF',accent:'#FFF9EF',button:'#A4492D',cta:'Explorar HILA'},
  grupo_listo:{subject:'El equipo está listo. ¡Nos vemos afuera!',pre:'Todos los registros de tu grupo están completos.',label:'GRUPO COMPLETO',title:'El equipo está listo.',hero:'form-cumbre.jpg',alt:'Personas viendo el atardecer desde una cumbre',surface:'#122A35',ink:'#FFF9EF',accent:'#E7B961',button:'#294CB5',cta:'Ver mi grupo'}
 }[e.tipo];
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
  '<table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="border-bottom:1px solid #D8D5CB;"><tr><td style="font-size:12px;letter-spacing:1px;color:#455967;font-weight:bold;padding:0 0 10px;">TU RESERVA</td></tr><tr><td style="font-size:22px;line-height:1.3;font-weight:bold;color:#122A35;padding:0 0 8px;">'+names+'</td></tr><tr><td style="font-size:15px;color:#455967;padding:0 0 14px;">'+e.cantidad+' lugar(es) reservado(s)</td></tr><tr><td style="padding:13px 0 16px;border-top:1px solid #D8D5CB;"><span style="font-size:12px;font-weight:bold;letter-spacing:.7px;color:#455967;">IMPORTE DE PRUEBA</span><br><span style="font-size:28px;font-weight:bold;color:#122A35;">$'+escapeHtml(money)+' <span style="font-size:14px;">MXN</span></span></td></tr></table>':
 individual?
  '<table role="presentation" width="100%" cellspacing="0" cellpadding="0"><tr><td width="44" style="vertical-align:top;padding:2px 12px 0 0;"><table role="presentation" cellspacing="0" cellpadding="0"><tr><td align="center" valign="middle" width="36" height="36" style="border:2px solid #A4492D;border-radius:24px;font-size:23px;font-weight:bold;color:#A4492D;">&#10003;</td></tr></table></td><td style="font-size:22px;line-height:1.3;font-weight:bold;color:#122A35;">Registro completado<br><span style="font-size:14px;font-weight:normal;color:#455967;">Participante '+e.numero+' · '+e.cantidad+' lugar(es) en el grupo</span></td></tr><tr><td colspan="2" style="padding:18px 0 12px;border-bottom:1px solid #D8D5CB;font-size:15px;line-height:1.5;color:#455967;"><strong style="color:#122A35;">Tu experiencia</strong><br>'+names+'</td></tr></table>':
  '<table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="border-bottom:1px solid #D8D5CB;"><tr><td style="font-size:16px;font-weight:bold;color:#122A35;padding:0 0 10px;">'+e.cantidad+' de '+e.cantidad+' participantes</td><td align="right" style="font-size:23px;font-weight:bold;color:#294CB5;padding:0 0 10px;">100%</td></tr><tr><td colspan="2" height="10" bgcolor="#294CB5" style="font-size:1px;height:10px;border-radius:8px;">&nbsp;</td></tr><tr><td colspan="2" style="font-size:14px;color:#455967;line-height:1.5;padding:13px 0 16px;">'+names+'</td></tr></table>';
 const next=purchase?'<h2 style="font-size:23px;line-height:1.2;margin:0 0 9px;color:#122A35;">El siguiente paso es reunir a tu grupo.</h2><p style="font-size:16px;line-height:1.6;margin:0;color:#455967;">Completa tu registro y comparte una invitación individual con cada acompañante por WhatsApp. En Mi aventura verás el progreso de todos.</p>':individual?'<h2 style="font-size:23px;line-height:1.2;margin:0 0 9px;color:#122A35;">Tu registro está listo. Nos vemos afuera.</h2><p style="font-size:16px;line-height:1.6;margin:0;color:#455967;">Tu organizador podrá ver que terminaste. No necesitas realizar otro pago ni compartir tus datos con tu grupo.</p>':'<h2 style="font-size:26px;line-height:1.2;margin:0 0 9px;color:#122A35;">La aventura se vive mejor juntos.</h2><p style="font-size:16px;line-height:1.6;margin:0;color:#455967;">Todos completaron su registro. Consulta Mi aventura para revisar el estado de tu reserva.</p>';
 const button='<table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr><td align="center" bgcolor="'+c.button+'" style="border-radius:8px;mso-padding-alt:17px 20px;"><a href="'+escapeHtml(link||SITE)+'" style="display:block;padding:17px 12px;background:'+c.button+';color:#FFFFFF;border-radius:8px;font-family:Arial,Helvetica,sans-serif;text-decoration:none;font-size:17px;font-weight:bold;">'+c.cta+' &nbsp;›</a></td></tr></table>';
 const privacy=link?'<p style="font-size:12px;line-height:1.5;color:#52636A;margin:12px 0 0;">Enlace privado del organizador de prueba, válido 7 días. No lo compartas con los participantes.</p>':'';
 const html='<!doctype html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"></head><body style="margin:0;padding:0;background:#EDE9E0;font-family:Arial,Helvetica,sans-serif;color:#122A35;"><div style="display:none!important;visibility:hidden;opacity:0;height:0;width:0;overflow:hidden;">'+c.pre+'</div><table role="presentation" width="100%" cellspacing="0" cellpadding="0" bgcolor="#EDE9E0" style="background:#EDE9E0;"><tr><td align="center" style="padding:16px 10px 28px;"><!--[if mso]><table role="presentation" width="560" align="center"><tr><td><![endif]--><table role="presentation" width="100%" cellspacing="0" cellpadding="0" bgcolor="#F8F4EA" style="max-width:560px;background:#F8F4EA;margin:auto;"><tr><td style="padding:13px 24px;background:#F8F4EA;border-bottom:1px solid #E3DED2;"><table role="presentation" width="100%" cellspacing="0" cellpadding="0"><tr><td><img src="'+SITE+'/hila-email-logo.png" alt="HILA · Sal a vivirlo." width="84" style="display:block;width:84px;height:auto;border:0;color:#153F2C;font-weight:bold;font-size:14px;"></td><td align="right" style="font-size:11px;letter-spacing:1px;color:#455967;">MODO DE PRUEBA</td></tr></table></td></tr><tr><td bgcolor="'+c.surface+'" style="background:'+c.surface+';padding:34px 26px 30px;"><p style="font-size:12px;line-height:1.4;letter-spacing:2px;font-weight:bold;margin:0 0 16px;color:'+c.accent+';">'+c.label+'</p><h1 style="font-family:Arial,Helvetica,sans-serif;font-size:38px;line-height:1.07;letter-spacing:-1.4px;font-weight:800;margin:0;color:'+c.ink+';">'+c.title+'</h1></td></tr><tr><td bgcolor="#DBD8CE"><img src="'+SITE+'/'+c.hero+'" alt="'+escapeHtml(c.alt)+'" width="560" style="display:block;width:100%;max-width:560px;height:auto;border:0;color:#122A35;"></td></tr><tr><td style="padding:28px 25px 30px;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0">'+section(details)+section(next)+'<tr><td>'+button+privacy+'</td></tr></table></td></tr><tr><td align="center" style="padding:22px 24px 25px;border-top:1px solid #D8D5CB;"><p style="font-size:17px;line-height:1.4;font-weight:bold;color:#122A35;margin:0 0 8px;">HILA · Sal a vivirlo.</p><p style="font-size:11px;line-height:1.55;color:#52636A;margin:0;">Correo de prueba. Sin cargos reales ni datos personales.<br>No es un boleto ni comprobante fiscal.</p></td></tr></table><!--[if mso]></td></tr></table><![endif]--></td></tr></table></body></html>';
 const text=c.title+'\n'+c.label+'\nExperiencias: '+e.experiencias.join(' · ')+'\n'+(purchase?'Lugares: '+e.cantidad+'\nImporte de prueba: $'+money+' MXN\nCompleta tu registro y comparte invitaciones individuales por WhatsApp.\n':individual?'Participante '+e.numero+' · Registro completado. No necesitas realizar otro pago.\n':'Registros completados: '+e.cantidad+' de '+e.cantidad+'\n')+c.cta+': '+(link||SITE)+'\n'+(link?'Enlace privado de prueba, válido 7 días. No lo compartas.\n':'')+'HILA · Sal a vivirlo. Correo de prueba, sin cargos reales.';
 return {subject:'[HILA PRUEBA] '+c.subject,html,text};
}
Deno.serve(async req=>{
 if(req.method!=='POST')return fail(405,'Método no permitido');
 const qa=Deno.env.get('HILA_QA_KEY')||'',provided=req.headers.get('x-hila-qa-key')||'';
 if(Deno.env.get('SUPABASE_URL')!==PROJECT||qa.length<32)return fail(503,'Configuración QA pendiente');
 const autoKey=Deno.env.get('HILA_CORREOS_AUTO_KEY')||'', autoProvided=req.headers.get('x-hila-correos-auto-key')||'';
 const manualAuth=provided.length<=256&&await same(qa,provided);
 const autoAuth=autoKey.length>=32&&autoKey.length<=256&&autoKey!==qa&&autoProvided.length<=256&&await same(autoKey,autoProvided);
 if(!manualAuth&&!autoAuth)return fail(403,'Acceso no autorizado');
 let body;
 try{if(!req.headers.get('content-type')?.toLowerCase().startsWith('application/json'))return fail(415,'Se requiere JSON');
 const reader=req.body?.getReader();if(!reader)return fail(400,'Solicitud inválida');let n=0,raw='';const decoder=new TextDecoder();for(;;){const {done,value}=await reader.read();if(done)break;n+=value.byteLength;if(n>512){await reader.cancel();return fail(400,'Solicitud demasiado grande');}raw+=decoder.decode(value,{stream:true});}body=JSON.parse(raw+decoder.decode());
 if(!body||typeof body!=='object'||Array.isArray(body))return fail(400,'Solicitud inválida');
 if(body.accion==='despachar'){
  if(!autoAuth||Object.keys(body).length!==1)return fail(403,'Despacho automático no autorizado');
 }else if(!manualAuth||Object.keys(body).length!==2||!['preparar','enviar'].includes(body.accion)||typeof body.reserva_id!=='string'||!UUID.test(body.reserva_id))return fail(400,'Solicitud inválida');
 }catch{return fail(400,'Solicitud inválida');}
 try{
 const db=JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS')||'{}').default||Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
 if(!db)return fail(503,'Configuración pendiente');
 const headers={'apikey':db,...(db.startsWith('sb_secret_')?{}:{Authorization:'Bearer '+db}),'Content-Type':'application/json'};
 const rpc=async(name,body)=>{const r=await fetch(PROJECT+'/rest/v1/rpc/'+name,{method:'POST',headers,body:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(8000)});if(!r.ok)throw Error('RPC QA');return r.json();};
 const automatic=body.accion==='despachar';
 if(automatic){
  const next=await rpc('hila_correos_auto_siguiente_qa',{});
  if(next?.ok!==true||next.ambiente!=='prueba')return fail(503,'Despacho automático no disponible');
  if(next.sin_pendientes===true)return reply(200,{ok:true,ambiente:'prueba',sin_pendientes:true,aceptados_ahora:0});
  if(!UUID.test(next.reserva_id||''))return fail(502,'Cola automática no válida');
  body.reserva_id=next.reserva_id;
 }
 const before=await rpc('hila_preparar_correos_qa',{p_reserva_id:body.reserva_id});
 if(before?.ok!==true||before.ambiente!=='prueba')return fail(409,'Reserva QA no elegible');
 const summary=r=>({ok:true,ambiente:'prueba',cantidad:r.cantidad,completos:r.completos,pendientes:r.pendientes,enviados:r.enviados,revision:r.revision});
 if(body.accion==='preparar')return reply(200,summary(before));
 const key=Deno.env.get('RESEND_API_KEY')||'',to=Deno.env.get('HILA_RESEND_TEST_TO')||'';
 if(!/^re_[A-Za-z0-9_-]{10,}$/.test(key)||!(/^[^\s@,;<>]+@[^\s@,;<>]+\.[^\s@,;<>]+$/).test(to)||to.length>254||/\.(test|invalid|example)$|@example\.(com|net|org)$/i.test(to))return fail(503,'Configura la clave de Resend y el destinatario de prueba autorizado');
 let accepted=0,review=0,limited=false;
 const max=automatic?2:8;
 for(let i=0;i<max;i++){
  const event=await rpc('hila_reclamar_correo_qa',{p_reserva_id:body.reserva_id});
  if(event?.limite_qa===true){limited=true;break;}
  if(event?.sin_pendientes===true)break;
  if(!validEvent(event,body.reserva_id))break;
  let providerId=null;
  try{
   const link=event.tipo==='registro_individual'?null:await organizerLink(event.reserva_id,qa);
   const email=render(event,link);
   const response=await fetch('https://api.resend.com/emails',{method:'POST',headers:{Authorization:'Bearer '+key,'Content-Type':'application/json','Idempotency-Key':'hila-qa/'+event.evento_id},body:JSON.stringify({from:'HILA QA <onboarding@resend.dev>',to:[to],...email}),redirect:'error',signal:AbortSignal.timeout(8000)});
   if(response.ok){const result=await response.json();if(typeof result.id==='string'&&/^[A-Za-z0-9_-]{1,100}$/.test(result.id))providerId=result.id;}
  }catch{/* No se reintenta automáticamente: el proveedor pudo haber recibido el correo. */}
  const finalized=await rpc('hila_finalizar_correo_qa',{p_evento_id:event.evento_id,p_aceptado:!!providerId,p_proveedor_id:providerId});
  if(finalized?.ok!==true)throw Error('No se pudo finalizar el evento');
  if(providerId)accepted++;else{review++;break;}
  if(i<max-1)await new Promise(resolve=>setTimeout(resolve,650));
 }
 const after=await rpc('hila_preparar_correos_qa',{p_reserva_id:body.reserva_id});
 if(after?.ok!==true)throw Error('No se pudo consultar el resultado');
 return reply(200,{...summary(after),aceptados_ahora:accepted,revision_ahora:review,limite_qa:limited,nota:'Aceptado por proveedor no significa entregado. Verifica la bandeja y el panel de Resend.'});
 }catch{return fail(502,'No se pudo confirmar el estado de los correos QA. Consulta la cola antes de repetir.');}
});
