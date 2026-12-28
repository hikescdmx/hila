# hila
Landing de Hila: experiencias al aire libre saliendo desde CDMX. Vía ferrata, Nevado de Colima, rapel y kayak al amanecer. Sal a vivirlo

## Checkout V2 — rama de desarrollo

Prototipo de navegación, exclusivamente para pruebas. Abrir `index.html` o `reservar.html` con un servidor estático o desde el ZIP de la rama. El checkout no realiza cobros, no crea reservas en un servidor, no envía correos y no conserva datos personales. Para probar usa `cliente@example.test` y el botón de datos ficticios en cada formulario.

Journey: experiencias y cantidad → resumen/checkout (100%, descuentos vigentes y requisitos) → estado de pago simulado (aprobado, pendiente, rechazado) → registro individual de los participantes → finalización. El resultado pendiente o rechazado no habilita el formulario; los botones de participantes en esta maqueta son locales. Recargar o cerrar la página reinicia la prueba.

Prueba de lógica sin dependencias: `node tests/booking-demo.test.js`. La validación visual y el flujo en navegadores reales requieren abrir el ZIP completo. El modo de desarrollo desactiva GA4 en `index.html` y `reservar.html`; los eventos de ejemplo se escriben únicamente en la consola, sin datos personales. No registra `purchase`. Otras páginas y el cotizador grupal original no forman parte del flujo de prueba.

### Pendientes antes de producción
- Definir catálogo y disponibilidad confiables en Supabase; validar precio, descuentos y cupo en el servidor.
- Integrar Mercado Pago en modo de pruebas, verificar webhooks, estados, monto y referencias; no aceptar confirmaciones del navegador.
- Emitir un enlace privado e independiente para cada participante, con caducidad y control de acceso; almacenar consentimientos y datos sensibles con acceso restringido. Recuperación por correo y recordatorios mediante Resend.
- Revisar requisitos, políticas de cancelación y aviso de privacidad para el pago previo al registro; definir revisión de aptitud y resolución de casos.
- Conectar eventos de GA4 únicamente tras consentimiento y pagos verificados; probar dispositivos reales y fallo/reintento antes del lanzamiento.

### Pulido de experiencia de compra
- Celebración visual únicamente en pago de prueba aprobado: paisaje original de Hila, insignia animada, confeti breve y soporte de movimiento reducido. Los estados pendiente y rechazado mantienen sus propios mensajes sin celebración.
- Registro individual con indicador de progreso y realce del participante completado. Las cuatro fichas de experiencia, FAQ y textos del flujo se alinearon con el registro después del pago. Los ajustes de términos y privacidad son borradores para revisión antes del lanzamiento.

### Registro individual QA conectado (local)
Descarga y extrae el ZIP de esta rama. En Windows, sin instalar Python,
ejecuta `iniciar-qa.bat` y abre http://127.0.0.1:5500/registro-qa.html.
Requiere desplegar la función de QA y emitir un token privado desde Supabase
(ver supabase/README.md, fase 4.4). No utiliza claves de administración.
El formulario muestra únicamente datos ficticios, comprueba acceso contra el
backend y registra el fixture. No es la landing de ventas ni procesa cobros.

## Antes de lanzamiento · migración obligatoria de autenticación

El panel Supabase anuncia retiro de las claves legacy a principios de 2027. HILA V2 usa temporalmente HILA_SUPABASE_ANON_KEY (JWT anon) en Cloudflare para las Edge Functions QA con verificación JWT actual. Antes de producción (y antes del retiro, si es anterior): migrar a claves publishable y autenticación de servidor/usuarios vigente; preservar verificación de firmas webhook, permisos mínimos, RLS y separación QA/producción; actualizar variables y probar flujos completos. No desactivar JWT sin una comprobación de autenticación equivalente en servidor. No enviar service_role, MP tokens ni HILA_QA_KEY al navegador. Rotar/revocar claves antiguas una vez verificado el reemplazo. **Bloqueante para lanzamiento.**

### Cloudflare QA conectado

El proyecto de prueba hila-3xn.pages.dev usa funciones Pages y secretos HILA_PREVIEW_KEY, HILA_QA_KEY y HILA_SUPABASE_ANON_KEY. La página usa solo clave de acceso de pruebas introducida por operador, no guarda credenciales. El checkout abre Mercado Pago de prueba y consulta el estado; no confirma desde navegador y permite continuar con registros ficticios individuales una vez confirmado por el servidor. El webhook debe registrar la reserva. No introducir datos reales. La URL pública está restringida para las operaciones de QA por clave, no para navegación visual. Antes de producción usar autenticación de usuario, controles de abuso y recuperación/expiración de los intentos.

### Registro web QA (Cloudflare)
- Desplegar en HILA-dev la nueva Edge Function `hila-registro-web-qa` desde `supabase/functions/hila-registro-web-qa/index.ts`, con verificación JWT activa. Reutiliza la configuración QA y RPC ya instaladas; no requiere migraciones SQL ni nuevos secretos.
- La reserva previa se recupera en la misma pestaña mediante sessionStorage (solo ID, selección y cantidad); introducir la clave de preview para consultar y emitir accesos individuales de 24 h. Reemitir invalida el acceso anterior. El enlace usa fragmento, se elimina del historial al cargar y solo se transmite por POST. El perfil es un fixture sin entrada de datos personales; el progreso se consulta contra Supabase.
- No habilitar pagos reales, fichas reales, correos ni producción hasta completar autenticación, control de abuso, revocaciones y reembolsos, privacidad y consentimiento.

### Mi aventura · invitaciones por WhatsApp (QA)
- Después de verificar una reserva, el operador abre Mi aventura con un acceso firmado HMAC, limitado al intento confirmado, válido 7 días. El acceso se comparte solo con el organizador y se guarda en sessionStorage en la pestaña; puede copiarse para volver. No lleva HILA_PREVIEW_KEY ni HILA_QA_KEY. No se envía por correo en QA.
- El servidor reutiliza hila-registro-web-qa para leer los lugares y sus estados; cada invitación individual tiene token de 24 h, de un solo uso, ligado a un participante existente (no crea cupo nuevo). Renovar invalida el anterior. Se comparte mediante WhatsApp por decisión del organizador; no se envían mensajes automáticamente. El panel no recibe datos personales.
- Progreso consultado automáticamente al volver a la pestaña y cada 15 segundos mientras está visible. No necesita clave preview para el panel después de abrirlo. Los enlaces de invitación generados se mantienen en memoria de la página; al recargar, la renovación invalida los anteriores.
- QA exclusivamente; para producción se requiere un esquema revocable/renovable de acceso y recuperación segura, autenticación y migración de claves, validación de estado de pago/reembolsos, controles de abuso y formularios/consentimientos reales. No habilitar venta real.

### Perfil de aventurero · formulario web QA
- El alcance de pagos de HILA V2 es exclusivamente Mercado Pago. No se integra PayPal.
- El build de Cloudflare publica el nuevo `registro-web-qa.html` bajo la ruta existente `/registro-qa`; el prototipo local permanece intacto. Una invitación válida abre un formulario de cuatro pasos (datos personales, ficha de salud, contacto de emergencia, revisión/consentimientos simulados), con validaciones en cliente y navegación anterior/siguiente.
- Para revisar el diseño sin crear un pago ni consumir un acceso, usar `https://hila-3xn.pages.dev/registro-qa?demo=1`. Esa vista no llama a Supabase ni modifica reservas. En una invitación válida, la única carga enviada es la acción y el token; el backend sigue registrando el fixture sintético predefinido, nunca los valores escritos en el formulario. No persistir valores locales ni utilizar datos reales. Los consentimientos y opciones de marketing/fotos son solo simulaciones.
- Antes de habilitar formularios reales: revisar minimización de datos, aviso/consentimientos, autorización de registros y acceso a salud, validaciones de servidor, recuperación y retención, autenticación moderna de Supabase y seguridad de producción.

### Persistencia variable QA (fase 8)
- Ejecutar `supabase/migrations/202612280008_hila_perfil_variable_qa.sql` en HILA-dev: instala el RPC de catálogo sintético y prueba la atomicidad con una reserva temporal revertida. No cambia pagos existentes ni abre ventas. Actualizar la Edge Function existente `hila-registro-web-qa` manteniendo JWT activo; no se requieren nuevos secretos.
- Con una invitación válida el formulario usa dos perfiles sintéticos predefinidos y opciones QA explícitas. Se transmite el identificador de perfil, opciones de catálogo y confirmaciones simuladas, nunca texto libre ni datos personales. Cloudflare, Edge y SQL verifican el catálogo; el RPC guarda los valores seleccionados, consume un token y no permite reutilización. La vista `?demo=1` sigue sin realizar solicitudes ni escrituras.
- Operadores QA pueden recuperar una reserva previamente confirmada en `/mi-aventura?recuperar=1` introduciendo el ID del intento y la clave de preview; no genera cobros. La clave no se almacena. El acceso de organizador se limita al intento y mantiene caducidad.
- Para producción, reemplazar el catálogo por validación y autorización reales, revisión de privacidad/consentimiento, permisos mínimos y procedimientos de acceso/retención/revocación. Preparar migración de JWT legacy. No habilitar datos ni cobros reales todavía.

### Resend · tres correos transaccionales QA
- Ejecutar `supabase/migrations/202612280009_hila_correos_qa.sql` en HILA-dev; crea cola privada y eventos para compra confirmada, participante completado y grupo listo. La prueba temporal se revierte, sin red. Los disparadores materializan eventos al confirmar la reserva y completar los registros. La restricción única por reserva/tipo/participante impide duplicados. No hay backfill global.
- Configurar `RESEND_API_KEY` (solo sending access) y `HILA_RESEND_TEST_TO` (correo de la propia cuenta Resend) como secretos de Supabase. Desplegar Edge Function `hila-correos-qa` con JWT activo, reutilizando HILA_QA_KEY. El sender QA es onboarding@resend.dev. No se acepta destinatario, asunto, HTML ni URL desde navegador; no se envía a correos ficticios de participantes.
- Abrir `/correos-qa` con la clave preview y un intento QA ya confirmado. Preparar materializa únicamente sus eventos verificables. Enviar es acción explícita del operador. Una reserva completa de N personas tiene N+2 mensajes; 20 intentos por ventana de 24 horas en QA. El reclamo es atómico y el Idempotency-Key deriva del evento. Si la respuesta es incierta no se reintenta automáticamente; revisar Resend. Aceptado por proveedor no equivale a entregado.
- El correo de compra y grupo listo incluyen enlace de organizador QA válido 7 días; el individual no contiene acceso del organizador ni información médica. No activar seguimiento de enlaces privados. En producción se requiere dominio verificado, recuperación revocable, destinatarios reales autorizados, despacho programado, control de cuota, revisión de rebotes, privacidad y migración de autenticación. No se habilita envío automático externo ni ventas reales en esta etapa.
