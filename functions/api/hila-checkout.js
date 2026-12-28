// Cloudflare Pages: isolated QA bridge. Never add production credentials here.
const SITE='https://hila-3xn.pages.dev', SB='https://unzkrabfiwbwovsjsbyj.supabase.co';
const UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const ORDER=/^ORDTST[A-Z0-9]{1,64}$/;
const money=v=>typeof v==='string'&&/^\d{1,10}\.\d{2}$/.test(v);
const reply=(status,data)=>new Response(JSON.stringify(data),{status,headers:{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store','X-Content-Type-Options':'nosniff','X-Robots-Tag':'noindex'}});
const fail=(status,error)=>reply(status,{ok:false,error});
async function same(a,b){
  if(typeof a!=='string'||typeof b!=='string'||a.length>256||b.length<32||b.length>256)return false;
  const h=async v=>new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(v)));
  const x=await h(a),y=await h(b);let d=0;for(let i=0;i<x.length;i++)d|=x[i]^y[i];return d===0;
}
function anon(k){
  try{const p=k.split('.');if(p.length!==3)return false;const v=JSON.parse(atob(p[1].replace(/-/g,'+').replace(/_/g,'/')));return v.role==='anon'&&(!v.ref||v.ref==='unzkrabfiwbwovsjsbyj');}catch{return false;}
}
async function read(req){
  const reader=req.body?.getReader();if(!reader)throw Error();let n=0,s='';const dec=new TextDecoder();
  for(;;){const {done,value}=await reader.read();if(done)break;n+=value.byteLength;if(n>1024){await reader.cancel();throw Error();}s+=dec.decode(value,{stream:true});}
  return JSON.parse(s+dec.decode());
}
export async function onRequest({request,env}){
  if(request.method!=='POST')return fail(405,'Método no permitido');
  if(new URL(request.url).origin!==SITE||request.headers.get('Origin')!==SITE)return fail(403,'Origen no autorizado');
  if(!env.HILA_PREVIEW_KEY||env.HILA_PREVIEW_KEY.length<32||!env.HILA_QA_KEY||env.HILA_QA_KEY.length<32||!anon(env.HILA_SUPABASE_ANON_KEY||'')||env.HILA_PREVIEW_KEY===env.HILA_QA_KEY)return fail(503,'Conexión QA pendiente de configuración');
  if(!await same(request.headers.get('x-hila-preview-key')||'',env.HILA_PREVIEW_KEY))return fail(403,'Clave de acceso de prueba incorrecta');
  if(!request.headers.get('content-type')?.toLowerCase().startsWith('application/json'))return fail(415,'Se requiere JSON');
  let b;try{b=await read(request);}catch{return fail(400,'Solicitud inválida');}
  if(!b||typeof b!=='object'||Array.isArray(b)||!UUID.test(b.intento_id||''))return fail(400,'Intento inválido');
  let fn,payload;
  if(b.accion==='crear'&&Object.keys(b).length===4&&Array.isArray(b.experiencias)&&b.experiencias.length>=1&&b.experiencias.length<=4&&b.experiencias.every(x=>['vf','col','rap','kay'].includes(x))&&new Set(b.experiencias).size===b.experiencias.length&&Number.isInteger(b.cantidad)&&b.cantidad>=1&&b.cantidad<=6){
    fn='hila-crear-checkout-qa';payload={intento_id:b.intento_id,experiencias:b.experiencias,cantidad:b.cantidad};
  }else if(b.accion==='crear_dinamico'&&Object.keys(b).length===4&&Array.isArray(b.salidas)&&b.salidas.length>=1&&b.salidas.length<=4&&b.salidas.every(x=>typeof x==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(x))&&new Set(b.salidas).size===b.salidas.length&&Number.isInteger(b.cantidad)&&b.cantidad>=1&&b.cantidad<=6){
    fn='hila-crear-checkout-qa';payload={intento_id:b.intento_id,salidas:b.salidas,cantidad:b.cantidad};
  }else if(b.accion==='estado_dinamico'&&Object.keys(b).length===2){
    fn='hila-verificar-checkout-qa';payload={intento_id:b.intento_id,registrar_reserva_qa:true};
  }else if(b.accion==='estado'&&Object.keys(b).length===2){
    fn='hila-verificar-checkout-qa';payload={intento_id:b.intento_id};
  }else return fail(400,'Acción o selección inválida');
  try{
    const upstream=await fetch(SB+'/functions/v1/'+fn,{method:'POST',redirect:'error',headers:{'Content-Type':'application/json','apikey':env.HILA_SUPABASE_ANON_KEY,'Authorization':'Bearer '+env.HILA_SUPABASE_ANON_KEY,'x-hila-qa-key':env.HILA_QA_KEY},body:JSON.stringify(payload),signal:AbortSignal.timeout(40000)});
    if(!upstream.ok)return fail(upstream.status===409?409:502,'No fue posible completar la consulta QA. Conserva el intento y consulta su estado.');
    const r=await upstream.json();
    if(r?.ok!==true||r.ambiente!=='prueba'||!ORDER.test(r.orden_id||'')||!money(r.total_mxn))return fail(502,'Respuesta QA no validada');
    if(b.accion==='crear'||b.accion==='crear_dinamico'){
      const u=new URL(r.checkout_url);
      if(r.intento_id!==b.intento_id||r.cantidad!==b.cantidad||r.experiencias!==(b.salidas||b.experiencias).length||r.estado!=='created'||r.estado_verificado!==true||r.pago_confirmado!==false||r.reserva_creada!==false||u.origin!=='https://www.mercadopago.com.mx'||u.pathname!=='/checkout/v1/redirect'||u.username||u.password||u.searchParams.get('order_id')!==r.orden_id)return fail(502,'Orden de prueba no validada');
      return reply(201,{ok:true,total_mxn:r.total_mxn,orden_id:r.orden_id,checkout_url:u.href});
    }
    const confirmed=r.pago_prueba_verificado===true&&r.confirmado_en_bd===true&&r.reserva_registrada===true&&r.registro_participantes===r.cantidad&&Number.isInteger(r.cantidad)&&r.cantidad>=1&&r.cantidad<=6;
    return reply(200,{ok:true,estado_mp:['created','processed','processing','action_required','failed','refunded','canceled','expired','charged_back'].includes(r.estado_mp)?r.estado_mp:'otro',total_mxn:r.total_mxn,pago_verificado:r.pago_prueba_verificado===true,reserva_confirmada:confirmed,apartado_liberado:r.apartado_liberado===true,participantes:confirmed?r.cantidad:0,formularios_habilitados:false});
  }catch{return fail(502,'No fue posible consultar el servidor QA. Revisa el estado antes de crear otra orden.');}
}
