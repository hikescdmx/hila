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
 const money=(e.total_centavos/100).toLocaleString('es-MX',{style:'currency',currency:'MXN'});
 const names=e.experiencias.map(escapeHtml).join(' · ');
 const rows=e.tipo==='compra_confirmada'?'<tr><td style="padding:9px 0;color:#56675b">Participantes</td><td align="right" style="font-weight:bold">'+e.cantidad+'</td></tr><tr><td style="padding:9px 0;color:#56675b">Importe de la reserva de prueba</td><td align="right" style="font-weight:bold">'+escapeHtml(money)+' MXN</td></tr>':e.tipo==='grupo_listo'?'<tr><td style="padding:9px 0;color:#56675b">Registros completados</td><td align="right" style="font-weight:bold">'+e.cantidad+' de '+e.cantidad+'</td></tr>':'<tr><td style="padding:9px 0;color:#56675b">Participante</td><td align="right" style="font-weight:bold">'+e.numero+'</td></tr>';
 const data={
 compra_confirmada:{subject:'¡Nos vamos de aventura! Tu reserva está confirmada',label:'Reserva confirmada',title:'¡Nos vamos de aventura!',message:'Tu reserva de prueba está confirmada. Reúne a tu grupo y comparte los accesos individuales desde Mi aventura.',cta:'Ir a Mi aventura'},
 registro_individual:{subject:'¡Ya eres parte de la aventura!',label:'Registro completado',title:'¡Ya eres parte de la aventura!',message:'Tu registro de prueba se completó correctamente. Tu lugar está reservado y no necesitas realizar otro pago.',cta:'Conocer Hila'},
 grupo_listo:{subject:'¡Tu grupo está listo para salir a vivirlo!',label:'Grupo completo',title:'¡Tu grupo está listo!',message:'Todos los participantes completaron su registro de prueba. Ya solo queda preparar las mochilas.',cta:'Consultar mi aventura'}
 }[e.tipo];
 const href=escapeHtml(link||SITE);
 const html='<!doctype html><html lang="es"><body style="margin:0;background:#f4f6f1;font-family:Arial,sans-serif;color:#203427"><table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background:#f4f6f1"><tr><td align="center" style="padding:24px 12px"><table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="max-width:600px;background:#fff;border-radius:20px;overflow:hidden"><tr><td style="padding:20px 26px;background:#fff"><img src="'+SITE+'/hila-logo-verde.svg" width="83" alt="Hila · Sal a vivirlo" style="display:block;max-width:83px"><p style="font-size:12px;color:#56675b;margin:10px 0 0">HILA · CORREO DE PRUEBA, SIN COBROS REALES</p></td></tr><tr><td><img src="'+SITE+'/band.jpg" width="600" alt="Paisaje de montaña" style="display:block;width:100%;height:auto;max-height:260px;object-fit:cover"></td></tr><tr><td style="padding:30px 26px"><span style="display:inline-block;background:#e6f1e5;color:#24583b;padding:7px 12px;border-radius:20px;font-size:13px;font-weight:bold">'+data.label+'</span><h1 style="font-size:30px;line-height:1.18;margin:16px 0 12px;color:#193f2c">'+data.title+'</h1><p style="font-size:16px;line-height:1.6;color:#56675b">'+data.message+'</p><table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background:#f3f6f0;border-radius:13px;padding:14px 16px;margin:20px 0"><tr><td colspan="2" style="font-size:14px;font-weight:bold;padding-bottom:10px">'+names+'</td></tr>'+rows+'</table><table role="presentation" width="100%" cellspacing="0" cellpadding="0"><tr><td align="center" bgcolor="#2e7d4f" style="border-radius:12px"><a href="'+href+'" style="display:block;background:#2e7d4f;color:#fff;text-decoration:none;font-size:16px;font-weight:bold;padding:16px;border-radius:12px">'+data.cta+'</a></td></tr></table>'+(link?'<p style="font-size:12px;line-height:1.5;color:#56675b">Este enlace de prueba es privado, solo para el organizador y válido durante 7 días. No lo reenvíes.</p>':'')+'<p style="font-size:12px;color:#68776b;margin:25px 0 0">Este mensaje contiene únicamente datos de prueba. No contiene fichas médicas ni información personal. No es un boleto ni un comprobante fiscal.</p></td></tr></table></td></tr></table></body></html>';
 return {subject:'[HILA PRUEBA] '+data.subject,html,text:data.title+'\n'+data.message+'\n'+e.experiencias.join(' · ')+'\n'+(e.tipo==='compra_confirmada'?'Importe de prueba: '+money+' MXN\n':'')+data.cta+': '+(link||SITE)+'\nMensaje de prueba, sin cobros reales.'};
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
