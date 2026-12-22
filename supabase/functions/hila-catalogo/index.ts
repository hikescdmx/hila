// HILA dev — catálogo de solo lectura. No obtiene datos de clientes.
// No poner claves en el código, navegador ni GitHub.
Deno.serve(async (req) => {
  const json = (status, body, extra = {}) => new Response(JSON.stringify(body), {
    status,
    headers: {"Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store", ...extra},
  });
  if (req.method !== "GET") {
    return json(405, {ok: false, error: "Método no permitido"}, {Allow: "GET"});
  }
  try {
    const projectUrl = Deno.env.get("SUPABASE_URL");
    const modern = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") || "{}").default;
    const legacy = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    const key = modern || legacy;
    if (!projectUrl || !key) return json(503, {ok: false, error: "Configuración pendiente"});
    const headers = {apikey: key, ...(modern ? {} : {Authorization: "Bearer " + key})};
    // Consulta fija, no usa parámetros del visitante ni nombres de tablas externos.
    const url = new URL("/rest/v1/salidas", projectUrl);
    url.searchParams.set("select", "id,experiencia_id,fecha_salida,fecha_regreso,capacidad,venta_habilitada,experiencias!inner(nombre,ubicacion,pagina,precio_centavos,moneda)");
    url.searchParams.set("order", "fecha_salida.asc");
    const upstream = await fetch(url, {method: "GET", headers, signal: AbortSignal.timeout(8000)});
    if (!upstream.ok) return json(502, {ok: false, error: "No fue posible consultar el catálogo"});
    const rows = await upstream.json();
    if (!Array.isArray(rows)) return json(502, {ok: false, error: "Respuesta inesperada del catálogo"});
    const experiencias = rows.map((r) => ({
      salida_id: r.id,
      experiencia_id: r.experiencia_id,
      nombre: r.experiencias.nombre,
      ubicacion: r.experiencias.ubicacion,
      pagina: r.experiencias.pagina,
      fecha_salida: r.fecha_salida,
      fecha_regreso: r.fecha_regreso,
      precio_centavos: r.experiencias.precio_centavos,
      precio_mxn: (r.experiencias.precio_centavos / 100).toFixed(2),
      moneda: r.experiencias.moneda,
      capacidad_referencia: r.capacidad,
      venta_habilitada: r.venta_habilitada,
    }));
    return json(200, {ok: true, ambiente: "desarrollo", experiencias});
  } catch {
    // Nunca devolver secretos, mensajes de proveedores ni detalles internos.
    return json(502, {ok: false, error: "No fue posible consultar el catálogo"});
  }
});
