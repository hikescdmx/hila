// Build only public HILA production assets. Never publish the repository root.
const fs = require('node:fs');
const path = require('node:path');
const root = __dirname;
const out = path.join(root, 'dist');
if (process.env.CF_PAGES_BRANCH && process.env.CF_PAGES_BRANCH !== 'release/hila-production') {
  throw new Error('HILA PROD: unexpected deployment branch');
}
const catalog = ['index.html','via-ferrata.html','nevado-de-colima.html','rapel-corral-de-piedra.html','kayak-xochimilco.html'];
const pages = [...catalog,'aviso-de-privacidad.html','terminos-y-condiciones.html','politicas-de-cancelacion.html','manager.html'];
const scripts = ['hila-landing-catalogo.js','hila-mapa.js','hila-manager-reporte.js'];
const media = /\.(?:png|jpe?g|gif|webp|avif|ico|svg|mp4|webm|woff2?|ttf|otf|css)$/i;
fs.rmSync(out,{recursive:true,force:true});
fs.mkdirSync(out,{recursive:true});
for(const file of pages){
  let html = fs.readFileSync(path.join(root,file),'utf8');
  if(!/<\/body>/i.test(html)) throw new Error('HTML inválido: '+file);
  // Analytics is intentionally inactive until launch.
  html=html.replace(/<script\b[^>]*\bsrc=["'](?:https:\/\/www\.googletagmanager\.com\/[^"']*|(?:\.\/)?hila-analytics\.js)["'][^>]*>\s*<\/script>/gi,'');
  if(catalog.includes(file)){
    const catalogScript=/<script\b[^>]*src=["'](?:\.\/)?hila-landing-catalogo\.js(?:\?[^"']*)?["'][^>]*>\s*<\/script>/i;
    const versionedCatalog='<script defer src="hila-landing-catalogo.js?v=20270101-cupos"></script>';
    html=catalogScript.test(html)?html.replace(catalogScript,versionedCatalog):html.replace(/<\/body>/i,versionedCatalog+'</body>');
    html=html.replace(/, desde \$1,000,/g,',').replace(/(var SHARE=")[^"]*(")/g,'$1Descubre esta aventura con HILA. Consulta las fechas disponibles. ¿Nos lanzamos?$2');
  }
  fs.writeFileSync(path.join(out,file),html);
}
for(const file of scripts) fs.copyFileSync(path.join(root,file),path.join(out,file));
// Private registration pages; the database independently gates every operation.
for(const file of ['registro.html','mi-aventura.html','hila-registro-prod.js','hila-mi-aventura-prod.js']) fs.copyFileSync(path.join(root,'production','web',file),path.join(out,file));
function copyMedia(dir,recursive){
  if(!fs.existsSync(path.join(root,dir)))return;
  for(const e of fs.readdirSync(path.join(root,dir),{withFileTypes:true})){
    if(e.name.startsWith('.')||/^vista-(?:celular|desktop)\./i.test(e.name))continue;
    const rel=path.join(dir,e.name);
    if(recursive&&e.isDirectory())copyMedia(rel,true);
    if(e.isFile()&&media.test(e.name)){
      fs.mkdirSync(path.dirname(path.join(out,rel)),{recursive:true});
      fs.copyFileSync(path.join(root,rel),path.join(out,rel));
    }
  }
}
copyMedia('.',false);
copyMedia('img',true);
copyMedia('assets',true);
fs.writeFileSync(path.join(out,'hila-email-logo.png'),Buffer.from(fs.readFileSync(path.join(root,'hila-email-logo.png.b64'),'utf8').trim(),'base64'));
// Public checkout; all payment operations remain independently gated.
for(const file of ['reservar.html','hila-checkout-prod.js']) fs.copyFileSync(path.join(root,'production','web',file),path.join(out,file));
fs.writeFileSync(path.join(out,'_headers'),[
  '/*',
  '  X-Robots-Tag: noindex, nofollow',
  "  Content-Security-Policy: script-src 'self' 'unsafe-inline' https://challenges.cloudflare.com; connect-src 'self' https://challenges.cloudflare.com; frame-src https://challenges.cloudflare.com; form-action 'none'; object-src 'none'; base-uri 'self'; frame-ancestors 'none'",
  '  X-Content-Type-Options: nosniff',
  '  Referrer-Policy: no-referrer',
  ''
].join('\n'));
fs.writeFileSync(path.join(out,'robots.txt'),'User-agent: *\nDisallow: /\n');
console.log('HILA PROD: prelaunch public build ready. QA and SQL excluded.');
