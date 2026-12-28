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
 const t=e.tipo, purchase=t==='compra_confirmada', individual=t==='registro_individual', group=t==='grupo_listo';
 const money=(e.total_centavos/100).toLocaleString('es-MX',{style:'currency',currency:'MXN'});
 const names=e.experiencias.map(escapeHtml);
 const c={
  compra_confirmada:{subject:'¡Ya tienes plan! Tu aventura HILA está confirmada',pre:'Tu reserva está confirmada. Ahora invita a tu grupo.',label:'PAGO CONFIRMADO',title:'¡Esto ya es una aventura!',message:'Ese plan que tanto querías hacer ya está reservado. Tú eliges con quién vivirlo; HILA se encarga de preparar la experiencia.',cta:'Organizar mi aventura',hero:'hero-nubes-poster-v2.jpg',alt:'Atardecer entre montañas',accent:'#DDE9B0',surface:'#173E2D',ink:'#FFFFFF',small:'#E7F1DE'},
  registro_individual:{subject:'¡Un paso más cerca de la aventura! Tu registro está listo',pre:'Recibimos tu registro. No tienes que realizar otro pago.',label:'REGISTRO COMPLETADO',title:'Tu aventura está cada vez más cerca.',message:'¡Qué gusto que seas parte de HILA! Tu registro ya está completo y vinculado a tu reserva. Ahora toca disfrutar la emoción de lo que viene.',cta:'Conocer HILA',hero:'q1-cumbre.jpg',alt:'Paisaje de montaña',accent:'#DCE9B4',surface:'#DCE9D8',ink:'#153C2A',small:'#315D41'},
  grupo_listo:{subject:'¡El equipo está completo! Aventura en camino',pre:'Todos los participantes terminaron sus registros.',label:'GRUPO COMPLETO',title:'¡Mochilas listas, equipo completo!',message:'Lo lograste: todos tus acompañantes completaron su registro. El grupo está unido y un paso más cerca de salir a vivirlo.',cta:'Ver mi grupo de aventura',hero:'form-fogata.jpg',alt:'Campamento con fogata frente a la montaña',accent:'#F4CC78',surface:'#173E2D',ink:'#FFFFFF',small:'#E7F1DE'}
 }[t];
 if(purchase&&e.experiencias.length===1){
  const n=e.experiencias[0].toLowerCase();
  if(n.includes('ferrata')){c.hero='vf1.jpg';c.alt='Paisaje de vía ferrata';}
  else if(n.includes('colima')){c.hero='col1.jpg';c.alt='Montañas del Nevado de Colima';}
  else if(n.includes('rapel')||n.includes('rappel')){c.hero='rap1.jpg';c.alt='Entorno natural de rapel';}
  else if(n.includes('kayak')){c.hero='kay1.jpg';c.alt='Kayak en la naturaleza';}
 }
 const href=escapeHtml(link||SITE);
 const tcell=(label,value)=>'<tr><td style="padding:9px 0;font-size:14px;color:#4C6252;vertical-align:top;">'+label+'</td><td align="right" style="padding:9px 0 9px 8px;color:#203B2A;font-size:15px;font-weight:700;vertical-align:top;">'+value+'</td></tr>';
 const nameRows=names.map(n=>'<tr><td style="padding:4px 0;font-size:16px;line-height:1.35;font-weight:700;color:#173E2D;">'+n+'</td></tr>').join('');
 const experiences='<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:separate;border-radius:18px;background:#F2F5EB;"><tr><td style="padding:18px 18px 8px;font-size:13px;color:#526B55;font-weight:700;">'+(names.length===1?'TU EXPERIENCIA':'TU PLAN DE AVENTURA')+'</td></tr><tr><td style="padding:0 18px 17px;"><table role="presentation" width="100%" cellspacing="0" cellpadding="0">'+nameRows+'</table></td></tr>'+(purchase?'<tr><td style="padding:0 18px 18px;"><table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="border-top:1px solid #DCE4D4">'+tcell('Lugares reservados',String(e.cantidad))+'</table><p style="font-size:12px;color:#536D55;margin:9px 0 2px;">TOTAL DE LA RESERVA (PRUEBA)</p><p style="font-size:27px;line-height:1.2;font-weight:bold;color:#173E2D;margin:0;">'+escapeHtml(money)+' <span style="font-size:13px;font-weight:normal">MXN</span></p></td></tr>':individual?'<tr><td style="padding:0 18px 16px;"><table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="border-top:1px solid #DCE4D4">'+tcell('Tu lugar','Participante '+e.numero)+tcell('Estado','<span style="color:#286947">✓ Registrado</span>')+'</table></td></tr>':'')+'</table>';
 const progress=group?'<table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background:#EAF2D9;border-radius:18px;"><tr><td style="padding:18px 18px 8px;color:#24543A;font-weight:bold;font-size:14px;">TU EQUIPO ESTÁ COMPLETO</td><td rowspan="2" align="right" style="padding:18px 18px 8px 4px;color:#286947;font-size:28px;line-height:1;font-weight:bold;">100%</td></tr><tr><td style="padding:0 18px 12px;color:#173E2D;font-size:24px;line-height:1;font-weight:bold;">'+e.cantidad+' de '+e.cantidad+'</td></tr><tr><td colspan="2" style="padding:0 18px 16px;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr><td height="9" bgcolor="#2E7D4F" style="height:9px;border-radius:8px;font-size:1px;">&nbsp;</td></tr></table><p style="margin:7px 0 0;color:#4C6252;font-size:13px;">Registros individuales completados</p></td></tr></table>':'';
 const next=purchase?'<table role="presentation" width="100%" cellspacing="0" cellpadding="0"><tr><td style="font-size:20px;font-weight:bold;color:#173E2D;padding-bottom:8px;">Tu siguiente paso: reúne a tu grupo.</td></tr><tr><td style="font-size:15px;line-height:1.6;color:#506354;padding-bottom:6px;">Entra a Mi aventura, completa tu perfil y comparte el enlace de cada acompañante por WhatsApp. Nosotros te avisaremos cuando todos estén registrados.</td></tr></table>':individual?'<table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background:#FBF6E7;border-radius:16px;"><tr><td style="padding:16px;color:#344F39;font-size:14px;line-height:1.6;"><strong style="color:#173E2D;">Ya cumpliste tu parte.</strong><br>Tu organizador verá el progreso actualizado. Conserva esta confirmación y coordina los detalles de la salida con tu grupo.</td></tr></table>':'<table role="presentation" width="100%" cellspacing="0" cellpadding="0"><tr><td style="font-size:20px;color:#173E2D;font-weight:bold;padding-bottom:8px;">Ahora solo queda disfrutar el camino.</td></tr><tr><td style="font-size:15px;line-height:1.6;color:#506354;">Consulta Mi aventura para revisar el estado de tu reserva y los detalles de tu grupo.</td></tr></table>';
 const spacer='<tr><td height="20" style="height:20px;font-size:1px;">&nbsp;</td></tr>';
 const button='<table role="presentation" width="100%" cellspacing="0" cellpadding="0"><tr><td align="center" bgcolor="#245F45" style="border-radius:14px;mso-padding-alt:17px 20px;"><a href="'+href+'" style="display:block;padding:17px 20px;color:#FFFFFF;background:#245F45;font-size:16px;font-weight:bold;text-decoration:none;border-radius:14px;">'+c.cta+' &nbsp;›</a></td></tr></table>';
 const privacy=link?'<p style="margin:12px 0 0;font-size:12px;line-height:1.5;color:#64766A;">Acceso privado del organizador de prueba, válido 7 días. No lo compartas con los participantes.</p>':'';
 const html='<!doctype html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"></head><body style="margin:0;padding:0;background:#F4F5ED;font-family:Arial,Helvetica,sans-serif;color:#173E2D;"><div style="display:none!important;visibility:hidden;opacity:0;color:transparent;height:0;width:0;overflow:hidden;">'+c.pre+'</div><table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background:#F4F5ED;"><tr><td align="center" style="padding:18px 12px 30px;"><table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="max-width:560px;margin:auto;"><tr><td style="padding:0 5px 12px;"><table role="presentation" width="100%" cellspacing="0" cellpadding="0"><tr><td style="font-size:28px;font-weight:900;letter-spacing:-1.8px;line-height:1;color:#173E2D;">HILA<span style="color:#2E7D4F;">.</span><span style="font-size:10px;letter-spacing:.5px;font-weight:normal;display:block;color:#48634E;padding-top:5px;">SAL A VIVIRLO</span></td><td align="right" style="color:#55705A;font-size:11px;letter-spacing:.3px;">RESERVA DE PRUEBA</td></tr></table></td></tr><tr><td style="background:#FFFFFF;border-radius:22px;overflow:hidden;border:1px solid #E0E7D9;"><table role="presentation" width="100%" cellspacing="0" cellpadding="0"><tr><td bgcolor="'+c.surface+'" style="background:'+c.surface+';padding:25px 24px 22px;border-radius:20px 20px 0 0;"><span style="display:inline-block;background:'+c.accent+';color:#173E2D;font-weight:bold;letter-spacing:.5px;font-size:11px;padding:7px 11px;border-radius:30px;">✓ '+c.label+'</span><h1 style="color:'+c.ink+';font-family:Arial,Helvetica,sans-serif;font-size:34px;line-height:1.08;letter-spacing:-1.1px;font-weight:900;margin:16px 0 10px;">'+c.title+'</h1><p style="color:'+c.small+';font-size:15px;line-height:1.6;margin:0;">'+c.message+'</p></td></tr><tr><td style="background:#D6E2D4;"><img src="'+SITE+'/'+c.hero+'" width="560" alt="'+escapeHtml(c.alt)+'" style="display:block;width:100%;max-width:560px;height:auto;border:0;background:#D6E2D4;"></td></tr><tr><td style="padding:24px 22px 26px;"><table role="presentation" width="100%" cellspacing="0" cellpadding="0"><tr><td>'+experiences+'</td></tr>'+spacer+(group?'<tr><td>'+progress+'</td></tr>'+spacer:'')+'<tr><td>'+next+'</td></tr>'+spacer+'<tr><td>'+button+privacy+'</td></tr></table></td></tr></table></td></tr><tr><td align="center" style="padding:22px 16px 0;font-size:13px;color:#536D55;line-height:1.5;"><strong style="font-size:17px;color:#24543A;">La vida se vive afuera.</strong><br>HILA · Sal a vivirlo.<p style="font-size:11px;color:#637465;margin:12px 0 0;">Correo de prueba. Sin cobros reales ni datos personales. No es un boleto ni comprobante fiscal.</p></td></tr></table></td></tr></table></body></html>';
 const text=c.title+'\n'+c.message+'\nExperiencias: '+e.experiencias.join(' · ')+'\n'+(purchase?'Lugares: '+e.cantidad+'\nImporte de prueba: '+money+' MXN\nCompleta tu perfil y comparte invitaciones individuales por WhatsApp.\n':individual?'Participante '+e.numero+' · Registro completado.\n':'Registros completados: '+e.cantidad+' de '+e.cantidad+'\n')+c.cta+': '+(link||SITE)+'\n'+(link?'Enlace privado de prueba, válido 7 días. No lo compartas.\n':'')+'HILA · Sal a vivirlo. Mensaje de prueba, sin cobros reales.';
 return {subject:'[HILA PRUEBA] '+c.subject,html,text};
}
Deno.serve(async req=>{
 if(req.method!=='POST')return fail(405,'Método no permitido');
 const qa=Deno.env.get('HILA_QA_KEY')||'',provided=req.headers.get('x-hila-qa-key')||'';
 if(Deno.env.get('SUPABASE_URL')!==PROJECT||qa.length<32)return fail(503,'Configuración QA pendiente');
 if(provided.length>256||!await same(qa,provided))return fail(403,'Acceso no autorizado');
 let body;
 try{if(!req.headers.get('content-type')?.toLowerCase().startsWith('application/json'))return fail(415,'Se requiere JSON');
 const reader=req.body?.getReader();if(!reader)return fail(400,'Solicitud inválida');let n=0,raw='';const decoder=new TextDecoder();for(;;){const {done,value}=await reader.read();if(done)break;n+=value.byteLength;if(n>512){await reader.cancel();return fail(400,'Solicitud demasiado grande');}raw+=decoder.decode(value,{stream:true});}body=JSON.parse(raw+decoder.decode());
 if(!body||typeof body!=='object'||Array.isArray(body)||Object.keys(body).length!==2||!['preparar','enviar'].includes(body.accion)||typeof body.reserva_id!=='string'||!UUID.test(body.reserva_id))return fail(400,'Solicitud inválida');
 }catch{return fail(400,'Solicitud inválida');}
 try{
 const db=JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS')||'{}').default||Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
 if(!db)return fail(503,'Configuración pendiente');
 const headers={'apikey':db,...(db.startsWith('sb_secret_')?{}:{Authorization:'Bearer '+db}),'Content-Type':'application/json'};
 const rpc=async(name,body)=>{const r=await fetch(PROJECT+'/rest/v1/rpc/'+name,{method:'POST',headers,body:JSON.stringify(body),redirect:'error',signal:AbortSignal.timeout(8000)});if(!r.ok)throw Error('RPC QA');return r.json();};
 const before=await rpc('hila_preparar_correos_qa',{p_reserva_id:body.reserva_id});
 if(before?.ok!==true||before.ambiente!=='prueba')return fail(409,'Reserva QA no elegible');
 const summary=r=>({ok:true,ambiente:'prueba',cantidad:r.cantidad,completos:r.completos,pendientes:r.pendientes,enviados:r.enviados,revision:r.revision});
 if(body.accion==='preparar')return reply(200,summary(before));
 const key=Deno.env.get('RESEND_API_KEY')||'',to=Deno.env.get('HILA_RESEND_TEST_TO')||'';
 if(!/^re_[A-Za-z0-9_-]{10,}$/.test(key)||!(/^[^\s@,;<>]+@[^\s@,;<>]+\.[^\s@,;<>]+$/).test(to)||to.length>254||/\.(test|invalid|example)$|@example\.(com|net|org)$/i.test(to))return fail(503,'Configura la clave de Resend y el destinatario de prueba autorizado');
 let accepted=0,review=0,limited=false;
 for(let i=0;i<8;i++){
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
  if(i<7)await new Promise(resolve=>setTimeout(resolve,650));
 }
 const after=await rpc('hila_preparar_correos_qa',{p_reserva_id:body.reserva_id});
 if(after?.ok!==true)throw Error('No se pudo consultar el resultado');
 return reply(200,{...summary(after),aceptados_ahora:accepted,revision_ahora:review,limite_qa:limited,nota:'Aceptado por proveedor no significa entregado. Verifica la bandeja y el panel de Resend.'});
 }catch{return fail(502,'No se pudo confirmar el estado de los correos QA. Consulta la cola antes de repetir.');}
});
