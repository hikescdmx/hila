// HILA-dev únicamente. Acceso individual QA, sin claves de administración en navegador.
// JWT del gateway OFF solo aquí: autorización por token privado, no por CORS.
// No acepta datos personales, no emite tokens, no crea reservas ni procesa pagos.
Deno.serve(async req=>{
  const origin="http://127.0.0.1:5500";
  const project="https://unzkrabfiwbwovsjsbyj.supabase.co";
  const cors=req.headers.get("origin")===origin?{"Access-Control-Allow-Origin":origin,"Vary":"Origin"}:{};
  const json=(status,body,extra={})=>new Response(JSON.stringify(body),{
    status,headers:{"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store",...cors,...extra}
  });
  if(Deno.env.get("SUPABASE_URL")!==project||Deno.env.get("HILA_LOCAL_QA_ENABLED")!=="true")
    return json(503,{ok:false,error:"Prueba local deshabilitada"});
  if(req.headers.get("origin")!==origin)return json(403,{ok:false,error:"Origen no permitido"});
  if(req.method==="OPTIONS")return new Response(null,{status:204,headers:{...cors,
    "Access-Control-Allow-Methods":"POST, OPTIONS","Access-Control-Allow-Headers":"content-type","Cache-Control":"no-store"}});
  if(req.method!=="POST")return json(405,{ok:false,error:"Método no permitido"},{Allow:"POST"});
  let input;
  try{
    if(!req.headers.get("content-type")?.toLowerCase().startsWith("application/json"))
      return json(415,{ok:false,error:"Se requiere application/json"});
    const reader=req.body?.getReader();if(!reader)return json(400,{ok:false,error:"Solicitud inválida"});
    let bytes=0,raw="";const decoder=new TextDecoder();
    for(;;){const {done,value}=await reader.read();if(done)break;bytes+=value.byteLength;
      if(bytes>512){await reader.cancel();return json(413,{ok:false,error:"Solicitud demasiado grande"});}
      raw+=decoder.decode(value,{stream:true});
    }
    input=JSON.parse(raw+decoder.decode());
    if(!input||typeof input!=="object"||Array.isArray(input)||Object.keys(input).length!==2||
      !["validar","completar"].includes(input.accion)||typeof input.token!=="string"||!/^[a-f0-9]{64}$/.test(input.token))
      return json(400,{ok:false,error:"Solicitud inválida; solo acción y acceso QA"});
  }catch{return json(400,{ok:false,error:"Solicitud inválida"});}
  try{
    const modern=JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS")||"{}").default;
    const dbKey=modern||Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if(!dbKey)return json(503,{ok:false,error:"Prueba local no configurada"});
    const rpc=async name=>{
      const r=await fetch(project+"/rest/v1/rpc/"+name,{method:"POST",redirect:"error",
        headers:{apikey:dbKey,...(modern?{}:{Authorization:"Bearer "+dbKey}),"Content-Type":"application/json"},
        body:JSON.stringify({p_token:input.token}),signal:AbortSignal.timeout(8000)});
      if(r.status!==200)throw new Error("RPC QA");
      return r.json();
    };
    if(input.accion==="validar"){
      const r=await rpc("hila_validar_acceso_prueba");
      if(r?.valido!==true||!Number.isInteger(r.numero)||r.numero<1||r.numero>6)
        return json(403,{ok:false,error:"Acceso inválido, vencido o utilizado"});
      return json(200,{ok:true,ambiente:"prueba",numero:r.numero,datos_ficticios:true});
    }
    // El RPC vuelve a validar el token y el pago persistido bajo bloqueo.
    const r=await rpc("hila_completar_participante_prueba");
    if(r?.ok!==true||r.ambiente!=="prueba"||!Number.isInteger(r.numero)||r.numero<1||r.numero>6||
      r.estado!=="completado"||r.token_consumido!==true)
      return json(403,{ok:false,error:"Acceso inválido, vencido o utilizado"});
    return json(200,{ok:true,ambiente:"prueba",numero:r.numero,registro_completado:true,datos_ficticios:true});
  }catch{return json(502,{ok:false,error:"No fue posible confirmar el registro; revisa antes de repetir"});}
});
