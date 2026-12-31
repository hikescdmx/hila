// HILA producción. Esta operación permanecerá cerrada hasta instalar su implementación comercial.
export function onRequest(){return new Response(JSON.stringify({ok:false,ambiente:'produccion',error:'Operación comercial todavía no habilitada.'}),{status:503,headers:{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store','X-Robots-Tag':'noindex'}});}
