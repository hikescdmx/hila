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
Descarga y extrae el ZIP de esta rama. Con Python 3 instalado en Windows,
ejecuta `iniciar-qa.bat` y abre http://127.0.0.1:5500/registro-qa.html.
Requiere desplegar la función de QA y emitir un token privado desde Supabase
(ver supabase/README.md, fase 4.4). No utiliza claves de administración.
El formulario muestra únicamente datos ficticios, comprueba acceso contra el
backend y registra el fixture. No es la landing de ventas ni procesa cobros.
