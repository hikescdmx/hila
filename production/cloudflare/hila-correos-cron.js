// HILA production email scheduler. Deploy as a standalone Cloudflare Worker.
// No public HTTP operation; only Cron Trigger may invoke the private Edge Function.
const URL = "https://dcuegwerwfqvyfievtcy.supabase.co/functions/v1/hila-correos-prod";
export default {
  async fetch() {
    return new Response("Not found", {status:404, headers:{"Cache-Control":"no-store"}});
  },
  async scheduled(controller, env) {
    const key = env.HILA_PROD_CORREOS_CRON_KEY || "";
    if (typeof key !== "string" || key.length < 40 || key.length > 256) {
      console.error("HILA cron: missing private credential");
      throw new Error("HILA cron not configured");
    }
    const active=env.HILA_PROD_CRON_ACTIVE==="true";
    const accion=active?"despachar":"diagnostico_cron";
    let result;
    try {
      const r=await fetch(URL,{method:"POST",headers:{"Content-Type":"application/json","x-hila-correos-cron-key":key},body:JSON.stringify({accion}),redirect:"error",signal:AbortSignal.timeout(35000)});
      if(!r.ok){console.error("HILA cron: Edge HTTP "+r.status);throw new Error("HILA cron Edge failure");}
      result=await r.json();
    }catch{throw new Error("HILA cron request not confirmed");}
    if(result?.ok!==true)throw new Error("HILA cron response not confirmed");
    if(!active){
      if(result.ambiente!=="produccion" || result.cron_autorizado!==true || result.envio_real!==false)throw new Error("HILA cron diagnostic not confirmed");
      console.info("HILA PROD cron autorizado; sin envio real");
      return;
    }
    if(result.ambiente!=="produccion")throw new Error("HILA cron environment invalid");
    console.info(JSON.stringify({evento:"hila_prod_correos_cron",aceptados:Number.isInteger(result.aceptados_ahora)?result.aceptados_ahora:0,revision:Number.isInteger(result.revision_ahora)?result.revision_ahora:0,deshabilitado:result.deshabilitado===true,limite:result.limite===true}));
  }
};
