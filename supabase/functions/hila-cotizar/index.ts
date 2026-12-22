// HILA-dev: cotización de solo lectura. POST no crea ni cobra una reserva.
// No solicita datos personales ni acepta importes enviados por el navegador.
Deno.serve(async (req) => {
  const json = (status, body, extra = {}) => new Response(JSON.stringify(body), {
    status,
    headers: {"Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store", ...extra},
  });
  if (req.method !== "POST") return json(405, {ok:false,error:"Método no permitido"}, {Allow:"POST"});
  let input;
  try {
    if (!req.headers.get("content-type")?.toLowerCase().startsWith("application/json")) {
      return json(415,{ok:false,error:"Se requiere application/json"});
    }
    if (Number(req.headers.get("content-length")) > 4096) return json(413,{ok:false,error:"Solicitud demasiado grande"});
    const reader = req.body?.getReader();
    if (!reader) return json(400,{ok:false,error:"Cuerpo requerido"});
    let bytes = 0, text = "";
    const decoder = new TextDecoder();
    for (;;) {
      const {done,value} = await reader.read();
      if (done) break;
      bytes += value.byteLength;
      if (bytes > 4096) {
        await reader.cancel();
        return json(413,{ok:false,error:"Solicitud demasiado grande"});
      }
      text += decoder.decode(value,{stream:true});
    }
    input = JSON.parse(text + decoder.decode());
  } catch {
    return json(400,{ok:false,error:"JSON inválido"});
  }
  const valid = ["vf","col","rap","kay"];
  if (!input || typeof input !== "object" || Array.isArray(input) ||
      Object.keys(input).some(k=>k!=="experiencias"&&k!=="cantidad") ||
      !Array.isArray(input.experiencias) || input.experiencias.length<1 || input.experiencias.length>4 ||
      !input.experiencias.every(k=>typeof k==="string"&&valid.includes(k)) ||
      new Set(input.experiencias).size!==input.experiencias.length ||
      !Number.isInteger(input.cantidad) || input.cantidad<1 || input.cantidad>6) {
    return json(400,{ok:false,error:"Selecciona de 1 a 4 experiencias distintas y de 1 a 6 personas"});
  }
  try {
    const projectUrl = Deno.env.get("SUPABASE_URL");
    const modern = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") || "{}").default;
    const legacy = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    const key = modern || legacy;
    if (!projectUrl || !key) return json(503,{ok:false,error:"Configuración pendiente"});
    const headers = {apikey:key,...(modern?{}:{Authorization:"Bearer "+key})};
    // El catálogo actual tiene una salida por experiencia. Si se añaden más,
    // requerir selección explícita de salida; nunca adivinar la fecha.
    const url = new URL("/rest/v1/salidas",projectUrl);
    url.searchParams.set("select","id,experiencia_id");
    url.searchParams.set("experiencia_id","in.("+input.experiencias.join(",")+")");
    const list = await fetch(url,{method:"GET",headers,signal:AbortSignal.timeout(8000)});
    if (!list.ok) return json(502,{ok:false,error:"No fue posible consultar las salidas"});
    const rows = await list.json();
    if (!Array.isArray(rows)) return json(502,{ok:false,error:"Respuesta inesperada"});
    const ids = [];
    for (const code of input.experiencias) {
      const matches = rows.filter(r=>r.experiencia_id===code);
      if (matches.length!==1 || typeof matches[0].id!=="string") {
        return json(409,{ok:false,error:"No hay una fecha única para cada experiencia"});
      }
      ids.push(matches[0].id);
    }
    const rpc = await fetch(new URL("/rest/v1/rpc/hila_cotizar",projectUrl),{
      method:"POST",headers:{...headers,"Content-Type":"application/json"},
      body:JSON.stringify({p_salidas:ids,p_cantidad:input.cantidad}),signal:AbortSignal.timeout(8000)
    });
    if (!rpc.ok) return json(502,{ok:false,error:"No fue posible calcular la cotización"});
    const c = await rpc.json();
    if (!c || !Number.isSafeInteger(c.total_centavos) || !Number.isSafeInteger(c.subtotal_centavos) ||
        !Number.isSafeInteger(c.descuento_centavos) || c.moneda!=="MXN" || !Array.isArray(c.salidas)) {
      return json(502,{ok:false,error:"Respuesta inesperada de cotización"});
    }
    return json(200,{ok:true,ambiente:"desarrollo",cotizacion:{
      cantidad:c.cantidad,moneda:c.moneda,subtotal_centavos:c.subtotal_centavos,
      descuento_pct:c.descuento_pct,descuento_centavos:c.descuento_centavos,
      total_centavos:c.total_centavos,total_mxn:(c.total_centavos/100).toFixed(2),
      reservable:c.reservable===true,
      salidas:c.salidas.map(s=>({salida_id:s.salida_id,experiencia_id:s.experiencia_id,
        nombre:s.nombre,fecha_salida:s.fecha_salida,fecha_regreso:s.fecha_regreso,
        precio_unitario_centavos:s.precio_unitario_centavos,
        cantidad:s.cantidad,lugares_disponibles:s.lugares_disponibles,
        venta_habilitada:s.venta_habilitada===true}))
    }});
  } catch {
    return json(502,{ok:false,error:"No fue posible calcular la cotización"});
  }
});
