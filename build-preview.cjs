// HILA V2: build an isolated visual QA site, never deploy the repository root.
const fs = require('node:fs');
const path = require('node:path');
const root = __dirname;
const out = path.join(root, 'dist');
const pages = ['index.html','reservar.html','via-ferrata.html','nevado-de-colima.html','rapel-corral-de-piedra.html','kayak-xochimilco.html','aviso-de-privacidad.html','terminos-y-condiciones.html','politicas-de-cancelacion.html','registro-qa.html','mi-aventura.html','correos-qa.html','correos-diseno.html','manager.html','catalogo-qa.html'];
const scripts = ['hila-booking.js','hila-analytics.js','hila-mapa.js','hila-checkout-online.js','hila-registro-form-web-qa.js','hila-mi-aventura.js','hila-correos-qa.js','hila-landing-catalogo.js'];
const media = /\.(?:png|jpe?g|gif|webp|avif|ico|svg|mp4|webm|woff2?|ttf|otf|css)$/i;
fs.rmSync(out, {recursive:true, force:true});
fs.mkdirSync(out, {recursive:true});
const notice = '<div role="status" style="position:fixed;bottom:10px;left:50%;transform:translateX(-50%);z-index:2147483647;background:#193f2c;color:white;font:600 12px/1.3 system-ui;padding:6px 12px;border-radius:18px;white-space:nowrap;pointer-events:none">HILA V2 · PRUEBA · Sin pagos reales</div>';
for (const file of pages) {
  let html = fs.readFileSync(path.join(root,file==='registro-qa.html'?'registro-web-qa.html':file),'utf8');
  if(file==='reservar.html') {
    // Retain historical recovery separately. All new reservations use the dynamic flow.
    fs.writeFileSync(path.join(out,'reservar-historico-qa.html'),html.replace(/<\/body>/i,'<script defer src="hila-checkout-online.js"></script>'+notice+'</body>'));
    html=fs.readFileSync(path.join(root,'catalogo-qa.html'),'utf8').replace('<title>HILA · Próximas aventuras de prueba</title>','<title>HILA · Reserva tu aventura</title>');
  }
  if(['index.html','via-ferrata.html','nevado-de-colima.html','rapel-corral-de-piedra.html','kayak-xochimilco.html'].includes(file)){
    html=html.replace(/<\/body>/i,'<script defer src="hila-landing-catalogo.js"></script></body>');
    html=html.replace(/, desde \$1,000,/g,',').replace(/(var SHARE=")[^"]*(")/g,'$1Descubre esta aventura con HILA. Consulta las fechas disponibles. ¿Nos lanzamos?$2');
  }
  if (!/<\/body>/i.test(html)) throw new Error('HTML inválido: '+file);
  fs.writeFileSync(path.join(out,file),html.replace(/<\/body>/i,notice+'</body>'));
}
for (const file of scripts) fs.copyFileSync(path.join(root,file),path.join(out,file));
function copyMedia(dir,recursive) {
  if (!fs.existsSync(path.join(root,dir))) return;
  for (const entry of fs.readdirSync(path.join(root,dir),{withFileTypes:true})) {
    if (entry.name.startsWith('.')) continue;
    const rel = path.join(dir,entry.name);
    if (recursive && entry.isDirectory()) copyMedia(rel,true);
    if (entry.isFile() && media.test(entry.name)) {
      fs.mkdirSync(path.dirname(path.join(out,rel)),{recursive:true});
      fs.copyFileSync(path.join(root,rel),path.join(out,rel));
    }
  }
}
copyMedia('.',false);
copyMedia('img',true);
copyMedia('assets',true);
// Raster copy of the existing HILA logo for email clients that do not support SVG.
fs.writeFileSync(path.join(out,'hila-email-logo.png'),Buffer.from(fs.readFileSync(path.join(root,'hila-email-logo.png.b64'),'utf8').trim(),'base64'));
fs.writeFileSync(path.join(out,'_headers'),[
  '/*',
  '  X-Robots-Tag: noindex, nofollow',
  "  Content-Security-Policy: script-src 'self' 'unsafe-inline'; connect-src 'self'; form-action 'none'; object-src 'none'; base-uri 'self'",
  '  X-Content-Type-Options: nosniff',
  '  Referrer-Policy: no-referrer',
  ''
].join('\n'));
fs.writeFileSync(path.join(out,'robots.txt'),'User-agent: *\nDisallow: /\n');
console.log('HILA V2: visual QA build ready. External requests/forms blocked; private QA and SQL excluded.');
