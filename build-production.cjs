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
const scripts = ['hila-landing-catalogo.js','hila-mapa.js'];
const media = /\.(?:png|jpe?g|gif|webp|avif|ico|svg|mp4|webm|woff2?|ttf|otf|css)$/i;
fs.rmSync(out,{recursive:true,force:true});
fs.mkdirSync(out,{recursive:true});
for(const file of pages){
  let html = fs.readFileSync(path.join(root,file),'utf8');
  if(!/<\/body>/i.test(html)) throw new Error('HTML inválido: '+file);
  // Analytics is intentionally inactive until launch.
  html=html.replace(/<script\b[^>]*\bsrc=["'](?:https:\/\/www\.googletagmanager\.com\/[^"']*|(?:\.\/)?hila-analytics\.js)["'][^>]*>\s*<\/script>/gi,'');
  if(catalog.includes(file)){
    if(!/<script\b[^>]*src=["'](?:\.\/)?hila-landing-catalogo\.js["']/i.test(html)){
      html=html.replace(/<\/body>/i,'<script defer src="hila-landing-catalogo.js"></script></body>');
    }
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
// Prelaunch booking page: no personal data, payment or reservation collection.
fs.writeFileSync(path.join(out,'reservar.html'),'<!doctype html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>HILA · Próximamente</title><style>*{box-sizing:border-box}body{margin:0;min-height:100vh;display:grid;place-items:center;background:#f3f1e9;color:#193f2c;font-family:system-ui,sans-serif;padding:24px}main{max-width:520px;background:white;padding:clamp(24px,6vw,48px);border-radius:24px;box-shadow:0 12px 48px #193f2c12}img{width:110px}h1{font-size:clamp(28px,5vw,42px);letter-spacing:-.04em;line-height:1.1}p{line-height:1.6;color:#53665c}a{display:inline-block;background:#193f2c;color:white;padding:14px 20px;border-radius:12px;text-decoration:none;font-weight:700}</style></head><body><main><img src="hila-logo-color.svg" alt="HILA"><h1>Tu próxima aventura está por comenzar.</h1><p>Las reservas aún no están abiertas. Muy pronto podrás elegir tu experiencia y reservar tus lugares.</p><a href="index.html#experiencias">Explorar experiencias</a></main></body></html>');
fs.writeFileSync(path.join(out,'_headers'),[
  '/*',
  '  X-Robots-Tag: noindex, nofollow',
  "  Content-Security-Policy: script-src 'self' 'unsafe-inline'; connect-src 'self'; form-action 'none'; object-src 'none'; base-uri 'self'; frame-ancestors 'none'",
  '  X-Content-Type-Options: nosniff',
  '  Referrer-Policy: no-referrer',
  ''
].join('\n'));
fs.writeFileSync(path.join(out,'robots.txt'),'User-agent: *\nDisallow: /\n');
console.log('HILA PROD: prelaunch public build ready. QA, SQL, and checkout excluded.');
