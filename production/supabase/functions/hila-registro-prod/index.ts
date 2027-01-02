// HILA PROD: private registration bridge. Never expose the service key.
// @ts-nocheck
const PROJECT="https://dcuegwerwfqvyfievtcy.supabase.co";
const TOKEN=/^[a-f0-9]{64}$/;
const json=(status,body)=>new Response(JSON.stringify(body),{status,headers:{"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store","Referrer-Policy":"no-referrer","X-Content-Type-Options":"nosniff"}});
const fail=(status,error)=>json(status,{ok:false,error});
const enc=new TextEncoder();
function eq(a,b){const x=enc.encode(a||""),y=enc.encode(b||"");if(x.length!==y.length)return false;let d=0;for(let i=0;i<x.length;i++)d|=x[i]^y[i];return d===0;}
async function body(req){const r=req.body?.getReader();if(!r)throw Error();let n=0,s="";const d=new TextDecoder();for(;;){const {done,value}=await r.read();if(done)break;n+=value.byteLength;if(n>12000){await r.cancel();throw Error();}s+=d.decode(value,{stream:true});}return JSON.parse(s+d.decode());}
Deno.serve(async req=>{
 if(req.method!=="POST")return fail(405,"Método no permitido.");
 const shared=Deno.env.get("HILA_PROD_EDGE_KEY")||"";
 if(Deno.env.get("SUPABASE_URL")!==PROJECT||shared.length<40)return fail(503,"Servidor no configurado.");
 if(!eq(req.headers.get("x-hila-internal-key"),shared))return fail(401,"No autorizado.");
 let key="";try{key=JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS")||"{}").default||"";}catch{}
 if(!key.startsWith("sb_secret_"))return fail(503,"Servidor no configurado.");
 let b;try{b=await body(req);}catch{return fail(400,"Solicitud inválida.");}
 if(!b||typeof b!=="object"||Array.isArray(b)||typeof b.token!=="string"||!TOKEN.test(b.token))return fail(400,"Acceso inválido.");
 let name,args;
 const count=Object.keys(b).length;
 if(b.accion==="organizador"&&count===2){name="hila_consultar_organizador_prod";args={p_token:b.token};}
 else if(b.accion==="invitacion"&&count===3&&Number.isInteger(b.numero)&&b.numero>=1&&b.numero<=6){name="hila_emitir_invitacion_prod";args={p_token_organizador:b.token,p_numero:b.numero};}
 else if(b.accion==="validar"&&count===2){name="hila_validar_invitacion_prod";args={p_token:b.token};}
 else if(b.accion==="completar"&&count===3&&b.perfil&&typeof b.perfil==="object"&&!Array.isArray(b.perfil)){name="hila_completar_perfil_prod";args={p_token:b.token,p_perfil:b.perfil};}
 else return fail(400,"Solicitud inválida.");
 try{
  const r=await fetch(PROJECT+"/rest/v1/rpc/"+name,{method:"POST",headers:{apikey:key,"Content-Type":"application/json"},body:JSON.stringify(args),redirect:"error",signal:AbortSignal.timeout(10000)});
  if(!r.ok)return fail(502,"Registro no disponible temporalmente.");
  const d=await r.json();if(d?.ok!==true)return fail(403,"Acceso no disponible, vencido o con datos inválidos.");
  if(b.accion==="invitacion"&&TOKEN.test(d.token)&&d.numero===b.numero)return json(200,{ok:true,token:d.token,numero:d.numero,expira_en:d.expira_en});
  if(d.ambiente!=="produccion")return fail(502,"Respuesta inválida.");
  if(b.accion==="organizador"&&Array.isArray(d.participantes)&&d.participantes.length<=6&&d.participantes.every(p=>Number.isInteger(p.numero)&&p.numero>=1&&p.numero<=6&&typeof p.activo==="boolean"&&typeof p.registro_completo==="boolean"))return json(200,{ok:true,participantes:d.participantes.map(({numero,activo,registro_completo,cedido})=>({numero,activo,registro_completo,cedido:cedido===true}))});
  if(b.accion==="validar"&&Number.isInteger(d.numero)&&d.numero>=1&&d.numero<=6&&typeof d.version==="string"&&d.version.length<=80)return json(200,{ok:true,numero:d.numero,version:d.version,cesion:d.cesion===true});
  if(b.accion==="completar"&&d.registro_completo===true)return json(200,{ok:true,registro_completo:true,cesion:d.cesion===true});
  return fail(502,"Respuesta inválida.");
 }catch{return fail(502,"Registro no disponible temporalmente.");}
});

