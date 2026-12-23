# HILA · Supabase (desarrollo)
Fase 2.1: esquema inicial para un proyecto vacío, todavía sin aplicación conectada.

1. En el proyecto Hila-dev, abrir SQL Editor > New query.
2. Copiar todo `migrations/202612220001_hila_initial.sql` y ejecutar una sola vez.
3. Confirmar cuatro filas en el resultado. En Table Editor > public deben aparecer seis tablas.
4. Revisar que los seis objetos tengan RLS activo y no tengan permisos de cliente (el script verifica los grants y falla si los detecta).

No repetir la migración si ya se aplicó; no borra ni reemplaza tablas. Los cupos (20) son referencias del sitio, no inventario confirmado. Las ventas permanecen deshabilitadas. No se incorpora ningún dato de clientes ni secreto al repo. La integración con el frontend aún no existe.

## Pendientes
- Validar el esquema en PostgreSQL/Supabase. Las restricciones y grants son iniciales, no un backend completo.
- Implementar operaciones transaccionales: calcular precios y descuentos desde catálogo, reservar cupos y liberar expirados, validar totales, conciliación/idempotencia, registro de eventos y webhooks verificados. No aceptar ni confiar en estados de pago del cliente.
- Acceso individual mediante token privado con caducidad y validación de pago. El backend debe gestionar las transiciones y comprobar que cada participante pertenece a su propia reserva.
- Diseñar y revisar si se requieren datos sensibles y contactos de emergencia; separar, restringir acceso, consentimientos, retención y eliminación antes de almacenar datos reales.
- Probar roles anon/authenticated con acceso denegado; service_role sólo en servidor. Pruebas de concurrencia, pago y seguridad antes de habilitar ventas.

## Fase 2.2 · Salud y emergencia
Después de aplicar y verificar la primera migración, ejecutar una sola vez
`migrations/202612220002_hila_participant_safety.sql`. Añade dos tablas vacías
ligadas a cada participante. El resultado debe indicar RLS activo y las tres
columnas de lectura en false. No habilita ninguna captura real ni modifica la
primera migración. La ficha de salud refleja las preguntas existentes; sangre
desconocida es válida y los datos son autodeclarados, no diagnóstico ni
verificación médica. No usar tipo sanguíneo declarado para decisiones clínicas.
La información de contacto de emergencia requiere confirmar que se informó
a la persona; la evidencia de consentimiento de salud deberá generarse en un
flujo autenticado y conservarse según la política aprobada. No registrar tokens.
No guardar datos reales hasta revisar finalidad de cada campo, aviso de
privacidad, consentimiento, permisos de operación, retención, eliminación,
registro de accesos y pruebas de autorización. No enviar fichas por correo,
analítica ni logs. Medicamentos específicos u otros campos requerirán validar
necesidad con los responsables de seguridad.

## Fase 2.3 · Edge Function de catálogo
En Hila-dev > Edge Functions > Deploy a new function > Via Editor:
crear `hila-catalogo`, reemplazar index.ts con el archivo de esta rama,
mantener la verificación JWT predeterminada y desplegar. En Test, método GET,
sin body, usar la autorización preconfigurada del dashboard. Debe devolver 200,
cuatro salidas, precios con dos decimales y venta_habilitada=false. No copiar
secretos: se leen de las variables del servidor provistas por Supabase.
No abrir CORS ni conectar la landing en esta prueba. No crea reservas y
no consulta participantes, salud o emergencias. En Node: `node tests/catalog-edge.test.js`
prueba el contrato con respuestas simuladas; falta probar el runtime alojado.
Para producción, definir autenticación, CORS, rate limits y despliegue
versionado. No desactivar JWT como solución a errores de prueba.

## Fase 2.4 · Cotización y reserva transaccional
Aplicar una vez `migrations/202612220003_hila_reservas.sql`. Comprueba permisos
sobre las dos funciones. No cambia catálogo ni habilita ventas. La creación de
reserva de prueba sólo se ejecuta desde SQL Editor por el propietario; no está
expuesta por API. `tests/hila_reservas_qa.sql` verifica cotización, descuento,
venta cerrada, idempotencia, y cupo agotado con datos ficticios y rollback.
Ejecutar sólo en Hila-dev vacío. Esperar 0 reservas, 0 pagos y 0 ventas habilitadas.
No se ha ejecutado en PostgreSQL local: validar en Supabase. La retención de 15
minutos es provisional para QA; no conectar pagos diferidos hasta diseñar
conciliación, expiraciones, reembolsos y pagos tardíos con bloqueos coherentes.
La prueba de cupos secuencial no sustituye una prueba de concurrencia.

## Fase 2.5 · Edge Function de cotización
Crear `hila-cotizar` en Hila-dev con el archivo
`functions/hila-cotizar/index.ts` (mantener nombre de archivo index.ts).
Mantener la verificación JWT predeterminada. Probar POST con Content-Type
application/json y cuerpo {"experiencias":["vf","col"],"cantidad":2}.
Esperar HTTP 200, total_mxn "20710.00", descuento_pct 5, reservable false.
No incluye PII, no crea reservas, no habilita CORS. El POST llama solamente
la función SQL de lectura; rechaza cantidades, códigos o importes inválidos.
La resolución por código exige una sola salida por experiencia. Si hay más
fechas, se requerirá selección explícita de salida. Las pruebas Node usan
respuestas simuladas: `node tests/quote-edge.test.js`; validar en Supabase.

## Fase 3.1 · Orden de Checkout Pro exclusivamente QA
En Hila-dev, guardar MP_TEST_ACCESS_TOKEN de la pestaña Prueba de Mercado Pago.
Crear otro secreto HILA_QA_KEY con valor aleatorio de al menos 32 caracteres
(no compartirlo ni guardarlo en el repositorio). Crear Edge Function
hila-crear-pago via Editor con functions/hila-crear-pago/index.ts, manteniendo
la verificación JWT. Test POST, Content-Type application/json y encabezado
x-hila-qa-key con valor de HILA_QA_KEY. Cuerpo de primer intento:
{"intento_id":"1961de29-845c-448d-8580-c2afb365f198"}
Reusar ese UUID si se repite una solicitud incierta; para una orden distinta
usar uno nuevo. La prueba requiere las cuatro ventas cerradas; cotiza 1 Kayak
por 1000.00 MXN desde SQL y crea una orden aislada en Mercado Pago. No escribe
reservas ni pagos ni habilita formularios. Esperar 201, ambiente prueba,
orden_id con prefijo ORDTST, estado created y checkout_url verificado. No
abrir el checkout si no se valida como prueba. No usar tarjetas reales.
El test local node tests/payment-edge.test.js simula la API, no comprueba
credenciales ni hace ninguna petición real. La persistencia, conciliación,
webhook firmado, confirmación, expiraciones, pagos tardíos y control de cupos
son pendientes antes de integrar la landing. No desplegar esta función en
producción (está restringida al proyecto Hila-dev y a QA).

## Fase 3.2 · Persistencia de pago QA
Solo en Hila-dev vacío, ejecutar una vez
`migrations/202612220004_hila_pago_qa.sql`. La instalación no crea registros.
Esperar acceso_anon=false, acceso_authenticated=false y acceso_service_role=true.
Después ejecutar `tests/hila_pago_qa.sql`: prueba transaccional con rollback,
importe incorrecto, reintento, conflicto de orden/intento, reserva pagada, pago
aprobado, participante pendiente y disponibilidad intacta. Esperar cero
reservas, pagos, participantes y ventas habilitadas. Este SQL requiere
validación en PostgreSQL alojado; no se ejecutó localmente.
Las reservas de QA quedan explícitamente marcadas es_prueba y no consumen
cupos. La RPC no verifica Mercado Pago por sí misma: solo debe llamarse tras
validación de la orden en servidor, nunca por el navegador. El webhook actual
sigue siendo de diagnóstico sin escrituras hasta validar esta migración.
Esta prueba de una plaza de Kayak no implementa ventas reales, pendientes,
conciliación de pagos tardíos, reembolsos ni tokens de participantes.

## Fase 3.3 · Webhook con registro automático QA
Después de instalar y validar la fase 3.2, actualizar únicamente
`hila-webhook/index.ts` con el archivo de esta rama. Mantener JWT desactivado
solo en este webhook, protegido por la firma HMAC de Mercado Pago. Mantener
secretos en Supabase y las cuatro ventas cerradas.
Ahora llama al RPC solo después de consultar la orden acreditada en el
proveedor. El RPC devuelve una reserva marcada es_prueba, un pago y un
participante pendiente; no genera enlaces ni recoge datos personales/medicos.
Si hay reintentos, se reconoce el mismo registro; un error de persistencia
responde 502 y no declara registro exitoso. No es una conciliación de pagos
tardíos, cambios de estado, reembolsos ni producción. Las órdenes anteriores
no se registran retroactivamente salvo nueva notificación válida del proveedor.
Probar una nueva orden Kayak de 1000 MXN con UUID nuevo y tarjeta de prueba.
Revisar Logs: reserva_registrada=true, registro_participantes=1,
formularios_habilitados=false. Confirmar las tablas con consulta de lectura
filtrada por intento. Las pruebas Node verifican el contrato con mocks; falta
validación de la llamada RPC real desde el webhook alojado.

## Fase 4.1 · Acceso individual QA (base de datos)
Solo Hila-dev con ventas cerradas y sin reservas reales. Ejecutar una vez
`migrations/202612220005_hila_acceso_participante_qa.sql` y después
`tests/hila_acceso_participante_qa.sql` usando las dos reservas QA existentes.
La instalación no emite tokens; la prueba emite tokens temporales y los revierte.
Solo servidor puede ejecutar emisión y validación; roles públicos y service_role
no pueden leer/escribir directamente la tabla de hashes. Los enlaces caducan
en 24 horas (valor provisional QA), la reemisión invalida el enlace anterior y
solo se admiten participantes pendientes de una reserva QA pagada con pago
aprobado persistido. No hay URL pública, envío de email, captura de PII ni
consumo de tokens en esta fase. La futura escritura requerirá revalidación y
consumo atómicos, y un mecanismo de conciliación de estados de pago antes de
producción. No exponer tokens en logs, URLs de analítica ni capturas.
El SQL requiere prueba real en Supabase; no se ejecutó localmente.

## Fase 4.2 · Registro individual atómico QA
Después de validar la fase 4.1, aplicar una sola vez
`migrations/202612220006_hila_completar_participante_qa.sql` y después
`tests/hila_completar_participante_qa.sql`. Solo en Hila-dev con dos reservas
QA pagadas, sin fichas ni accesos existentes. El RPC servidor recibe únicamente
el token; escribe datos ficticios constantes, nunca datos de clientes. Comprueba
estado del pago persistido, caducidad, reemisión y consumo bajo bloqueo, y guarda
perfil, salud, contacto y consumo en una misma transacción. La prueba verifica
un fallo de inserción intermedio con rollback, aislamiento, rechazo de acceso
reutilizado y revierte todo. La evidencia de consentimiento es ficticia,
no legal ni médica. No se abre ningún endpoint ni se conecta el formulario
público aún; pendiente conciliación de reembolsos/cambios de estado, seguridad
de endpoints, privacidad, validación de datos reales y pruebas de concurrencia.
SQL pendiente de ejecución en Supabase; no se probó en PostgreSQL local.

## Fase 4.3 · Edge Function privada de prueba del formulario
Después de validar las migraciones 5 y 6 y sus pruebas con rollback, crear
`hila-formulario-qa` en Hila-dev, conservar JWT activado, desplegar el index.ts
de la rama. Test POST JSON con x-hila-qa-key y cuerpo
{"intento_id":"3a79312c-a85f-4993-a89d-06de05911670","numero":1}.
Esta prueba sí persiste un formulario ficticio marcado QA en esa reserva
existente. No paga ni crea reservas. Emite, valida, completa y comprueba que
el token consumido no se pueda validar ni volver a usar. No devuelve el token,
ni acepta datos de clientes, ni abre CORS. Un participante ya completado
devuelve 409; si se pierde la respuesta comprobar estado antes de repetir.
Las llamadas son independientes; el RPC de escritura y consumo es atómico,
pero una falla de red posterior a la escritura no implica rollback del RPC.
No es un formulario público. Los tests Node usan mocks; comprobar en Supabase.

## Fase 4.4 · Formulario visual de prueba local
No modificar checkout público. En Hila-dev crear la Edge Function
`hila-formulario-local-qa` con index.ts de esta rama. Desactivar JWT del gateway
únicamente en esta función como en el webhook, porque autentica con el acceso
individual de 64 caracteres (no CORS como autenticación). Guardar
`HILA_LOCAL_QA_ENABLED=true` en Edge Function Secrets; quitarlo o cambiarlo a
false tras la prueba. No exponer la emisión de tokens, no usar claves privadas
en el cliente. CORS admite únicamente http://127.0.0.1:5500. No abrir desde
file:// ni permitir origin null. Descargar ZIP de la rama y extraer; en Windows
ejecutar iniciar-qa.bat (PowerShell incluido en Windows; no necesita Python). Abrir
http://127.0.0.1:5500/registro-qa.html. Usar el token emitido por el SQL Editor
para el participante pendiente de la primera reserva QA, jamás compartirlo ni
incluirlo en una URL. El formulario solo muestra y guarda el fixture del
servidor, no acepta PII; al guardar consume el token. No crea pagos ni reservas.
El endpoint se debe deshabilitar al terminar; todavía no es producción.
Pendientes: flujo completo de compra conectado a servidor, entrega de tokens
por canal seguro, rate limiting y revisión de privacidad y formularios reales.

## Fase 5.1 · Checkout múltiple QA
Después de validar el formulario local y deshabilitar HILA_LOCAL_QA_ENABLED,
aplicar una vez `migrations/202612220007_hila_checkout_multiple_qa.sql` y luego
`tests/hila_checkout_multiple_qa.sql`. No crea órdenes de Mercado Pago, no
habilita venta comercial y no guarda información real. Congela la selección
y el precio de servidor en un intento QA; exige vínculo único con orden
ORDTST y su importe antes de permitir registro transaccional de reserva,
detalles, pago y un participante por persona. Una repetición con otra selección
o importe falla. El RPC de confirmación exige validación previa del proveedor
en el backend; no es accesible por cliente ni implementa capacidad comercial
o conciliación de reembolsos. El webhook y creador de órdenes anteriores
siguen en su escenario de una persona/una experiencia hasta conectar los
nuevos RPC. La prueba SQL usa una orden ficticia y rollback, no hace llamadas
externas. Aún no se ejecutó este SQL en PostgreSQL local.

## Fase 5.2 · Órdenes múltiples QA y webhook
Después de validar la migración 7 y pruebas SQL, crear
`hila-crear-checkout-qa` con index.ts de esta rama (JWT activado, x-hila-qa-key
privado), actualizar el index.ts de `hila-webhook` (JWT desactivado y firma HMAC).
No modificar la función anterior hila-crear-pago. Crear una orden QA solo
con UUID v4, códigos de experiencias y cantidad. El servidor congela el precio,
crea la orden ORDTST y vincula el importe antes de devolver el checkout.
Mercado Pago muestra una sola línea agregada por el total; Supabase conserva
cada experiencia. El webhook reconoce el prefijo hila-checkout-qa- y consulta
el intento antes de verificar importes, financiación y estado. Mantiene el flujo
anterior de hila-qa-. No introducir PII ni usar tarjetas reales. La verificación
manual anterior solo admite el flujo antiguo; nueva reconciliación de órdenes
múltiples, cambios de estado, cupos, expiraciones y conexión de frontend
pendientes. Tests Node usan mocks; validar en Supabase con credenciales QA.

## Fase 5.3 · Diagnóstico privado de orden múltiple
Crear `hila-verificar-checkout-qa` con index.ts, JWT activo y x-hila-qa-key.
Test POST {"intento_id":"e4638b1f-cd15-4270-907e-5155345cbb72"}.
Consulta el intento ya vinculado y consulta Mercado Pago; no escribe por
defecto. Devuelve solo estados limitados, importes y diagnóstico de validación.
Si todos coinciden, se permite recuperar la reserva QA con el mismo body y
"registrar_reserva_qa":true. No volver a pagar. No registra si alguna comprobación
falla. No implementa conciliación completa ni habilita formularios públicos.
