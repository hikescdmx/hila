// HILA-dev: prueba privada del formulario. No acepta PII ni expone tokens.
// Mantener JWT del gateway, no CORS y nunca desplegar en producción.
Deno.serve(async req=>{
  const json=(status,body,extra={})=>new Response(JSON.stringify(body),{
    status,headers:{"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store",...extra}
  });
  if(req.method!=="POST")return json(405,{ok:false,error:"Método no permitido"},{Allow:"POST"});
  const project="https://unzkrabfiwbwovsjsbyj.supabase.co";
  const key=Deno.env.get("HILA_QA_KEY");
  if(!key||key.length<32||Deno.env.get("SUPABASE_URL")!==project)
    return json(503,{ok:false,error:"Configuración QA pendiente"});
  const supplied=req.headers.get("x-hila-qa-key")||"";
  if(supplied.length>256)return json(403,{ok:false,error:"Acceso QA denegado"});
  const hash=async s=>new Uint8Array(await crypto.subtle.digest("SHA-256",new TextEncoder().encode(s)));
  const a=await hash(key),b=await hash(supplied);
  let diff=0;for(let i=0;i<a.length;i++)diff|=a[i]^b[i];
  if(diff)return json(403,{ok:false,error:"Acceso QA denegado"});
  const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
  let input;
  try{
    if(!req.headers.get("content-type")?.toLowerCase().startsWith("application/json"))
      return json(415,{ok:false,error:"Se requiere application/json"});
    const reader=req.body?.getReader();if(!reader)return json(400,{ok:false,error:"Cuerpo requerido"});
    const decoder=new TextDecoder();let raw="",bytes=0;
    for(;;){const {done,value}=await reader.read();if(done)break;bytes+=value.byteLength;
      if(bytes>512){await reader.cancel();return json(413,{ok:false,error:"Solicitud demasiado grande"});}
      raw+=decoder.decode(value,{stream:true});
    }
    input=JSON.parse(raw+decoder.decode());
    if(!input||typeof input!=="object"||Array.isArray(input)||Object.keys(input).length!==2||
      typeof input.intento_id!=="string"||!uuid.test(input.intento_id)||
      !Number.isInteger(input.numero)||input.numero<1||input.numero>6)
      return json(400,{ok:false,error:"Se requiere intento_id UUID v4 y numero de participante; no se aceptan datos personales"});
  }catch{return json(400,{ok:false,error:"JSON inválido"});}
  try{
    const modern=JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS")||"{}").default;
    const dbKey=modern||Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if(!dbKey)return json(503,{ok:false,error:"Configuración QA pendiente"});
    const headers={apikey:dbKey,...(modern?{}:{Authorization:"Bearer "+dbKey}),"Content-Type":"application/json"};
    const query=async(table,params)=>{
      const url=new URL(project+"/rest/v1/"+table);
      for(const [k,v] of Object.entries(params))url.searchParams.set(k,String(v));
      const res=await fetch(url,{method:"GET",redirect:"error",headers,signal:AbortSignal.timeout(8000)});
      if(res.status!==200)throw new Error("Consulta QA");
      return res.json();
    };
    const rpc=async(name,body)=>{
      const res=await fetch(project+"/rest/v1/rpc/"+name,{
        method:"POST",redirect:"error",headers,body:JSON.stringify(body),signal:AbortSignal.timeout(8000)
      });
      if(res.status!==200)throw new Error("Operación QA");
      return res.json();
    };
    const reservas=await query("reservas",{select:"id,es_prueba,estado,cantidad",id:"eq."+input.intento_id,limit:2});
    if(!Array.isArray(reservas)||reservas.length!==1||reservas[0]?.id!==input.intento_id||
      reservas[0].es_prueba!==true||reservas[0].estado!=="pagada"||
      !Number.isInteger(reservas[0].cantidad)||reservas[0].cantidad<input.numero)
      return json(409,{ok:false,error:"Reserva QA no elegible"});
    const participantes=await query("participantes",{select:"id,reserva_id,numero,estado",reserva_id:"eq."+input.intento_id,numero:"eq."+input.numero,limit:2});
    const p=Array.isArray(participantes)&&participantes.length===1?participantes[0]:null;
    if(!p||typeof p.id!=="string"||!uuid.test(p.id)||p.reserva_id!==input.intento_id||p.numero!==input.numero)
      return json(409,{ok:false,error:"Participante QA no elegible"});
    if(p.estado==="completado")
      return json(409,{ok:false,ambiente:"prueba",error:"Participante ya completado; no se repite el registro"});
    if(p.estado!=="pendiente")return json(409,{ok:false,error:"Participante QA no elegible"});
    const issued=await rpc("hila_emitir_acceso_prueba",{p_participante_id:p.id});
    if(issued?.ok!==true||typeof issued.token!=="string"||!/^[a-f0-9]{64}$/.test(issued.token))
      return json(409,{ok:false,error:"Acceso QA no emitido"});
    // El token nunca vuelve al cliente, no va en la URL y no se imprime.
    const args={p_token:issued.token};
    const valid=await rpc("hila_validar_acceso_prueba",args);
    if(valid?.valido!==true||valid.participante_id!==p.id||valid.numero!==p.numero)
      return json(409,{ok:false,error:"Acceso QA no validado"});
    const completed=await rpc("hila_completar_participante_prueba",args);
    if(completed?.ok!==true||completed.ambiente!=="prueba"||completed.numero!==p.numero||
      completed.estado!=="completado"||completed.token_consumido!==true)
      return json(409,{ok:false,error:"Registro QA no confirmado"});
    const retry=await rpc("hila_validar_acceso_prueba",args);
    if(retry?.valido!==false)return json(502,{ok:false,error:"Registro completado, bloqueo no confirmado; revisar QA"});
    const replay=await rpc("hila_completar_participante_prueba",args);
    if(replay?.ok!==false)return json(502,{ok:false,error:"Registro completado, rechazo de reutilización no confirmado; revisar QA"});
    return json(200,{ok:true,ambiente:"prueba",intento_id:input.intento_id,numero:p.numero,
      acceso_emitido:true,acceso_validado:true,registro_completado:true,token_consumido:true,
      reutilizacion_bloqueada:true,datos_ficticios:true,formularios_publicos:false});
  }catch{return json(502,{ok:false,error:"No fue posible confirmar el flujo QA; revisar estado antes de repetir"});}
});
