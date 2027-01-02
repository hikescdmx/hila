# HILA · Saldo y cesión — integración pendiente

015 instala únicamente la base privada de saldo. No habilita la emisión o uso;
no modifica dinero, reservas, correos, inventario, ni accesos existentes.
No concede ningún RPC al navegador ni a service_role.

## Decisiones aprobadas
- Saldo en MXN, vigencia seis meses calendario desde emisión, sin reiniciar vigencia.
- El remanente permanece disponible; se aplica al total de la nueva reserva después del descuento comercial.
- Código de alta entropía, ligado al correo del comprador original. No exponer ni registrar códigos en URL, analítica ni logs.
- Pago de diferencia por Mercado Pago; si cubre todo, confirmación propia sin inventar una operación en Mercado Pago.
- Aviso del cliente a 8 días o más habilita saldo; aplicar recálculo de descuento de la política. A 7 días o menos, no.
- Cesión gratuita con aviso hasta 48 horas antes; nuevo perfil y revocación del acceso anterior.

## Dependencias antes de habilitar
- Adaptar el motor 014: la restricción actual exige referencia MP para cancelaciones positivas; separar saldo emitido de dinero devuelto, mantener contabilidad y liberación de lugares en una transacción. Una cancelación de pedido pagado con saldo/tarjeta no puede devolver más dinero que el cargo externo: conciliar ambas fuentes y conservar trazabilidad/vigencias del saldo original.
- Comisión real y conciliación proveedor: excluir saldo de la base de comisión y de reembolsos enviados a MP; no usar estimaciones como cobro real.
- Integrar preparación de checkout y retención de saldo en una sola transacción, cotización ligada al comprador y validación en backend. El checkout actual exige orden MP para confirmar; añadir un camino explícito para 100% saldo, no generar IDs de pago ficticios. Confirmación mixta debe verificar sólo el monto externo, luego consumir el saldo y persistir la reserva a total comercial.
- Liberar retención sólo cuando el intento esté definitivamente liberado y cualquier estado MP incierto haya sido conciliado. Verificar carreras, webhooks y reintentos.
- Emisión y recuperación del código sólo a destinatario verificado del comprador; envío Resend idempotente con rotación controlada si se pierde confirmación. Nunca enviar código en logs ni mostrarlo a operadores sin necesidad.
- Separar métricas en Manager: venta comercial, cobro MP, saldo emitido/consumido/disponible/expirado, efectivo devuelto.
- Cesión por lugar/experiencia: actualmente participantes son únicos por número de reserva y fichas se ligan al participante, no al lugar. Evitar reemplazar todo un paquete cuando se cede una sola actividad. Modelar vínculo por lugar, revocar invitación afectada, proteger fichas/consentimientos y emitir nuevo acceso. La fecha actual sólo tiene día: definir hora real de inicio o usar un límite conservador hasta que esté disponible; no inventar hora.
- Probar en entorno sin dinero real: 100% saldo, saldo parcial + MP, remanente, caducidad, duplicados, callback tardío, cancelaciones de pago mixto, cesión de una actividad de un paquete, permisos, descuentos; compatibilidad de MP hasta 24 mensualidades.
- Mantener ventas cerradas hasta validar lo anterior.


## Avance del borrador de checkout (sin desplegar)
- `drafts/hila_prod_saldo_checkout_018.sql`: cotización privada por código y correo,
  precio después del descuento, separación exacta en centavos entre saldo, cobro externo
  y remanente. Confirmación de saldo total sin fila MP, mixta por la diferencia,
  elegibilidad de registro/correos y datos desglosados para Manager.
- Las rutas heredadas de asociación, confirmación y liberación rechazan intentos
  que tengan una aplicación de saldo. La integración futura debe dirigirlos a la
  ruta específica. Las funciones nuevas siguen sin permisos de ejecución externos.
- `drafts/hila_prod_saldo_checkout_regresion.sql`: escenarios sintéticos para una
  emisión de 5800, canje de 4000 sin MP, remanente 1800, pago mixto de 4000 a
  24 mensualidades, liberación por expiración de orden y reintentos. Incluye
  bloqueo de cotización ajena y del importe obsoleto, verificación de fichas y cola
  de correos. Pendiente ejecutar en PostgreSQL aislado, no en producción.
- No se debe instalar el borrador ni activar la función: aún faltan el endpoint
  protegido por Turnstile, UI, entrega segura del código de saldo, conciliación
  de las cancelaciones con dos fuentes y regresión efectiva.
- Decisión comercial aprobada: si la compra se cancela por HILA después de vencer
  el crédito original, emitir exclusivamente la porción de crédito recuperable con
  seis meses nuevos desde la aplicación de la cancelación. Si el cliente cancela,
  la porción de crédito conserva su vigencia original (si venció, no se reactiva).
  No convertir saldo a efectivo. Si el crédito todavía es válido, se restituye
  al mismo código con su vigencia original en ambos casos.
- Borrador `drafts/hila_prod_saldo_cancelacion_fuentes.sql`: cálculo acumulativo
  por fuente sin diferencias de redondeo, comisión limitada a la porción
  de dinero, restitución auditada y emisión excepcional por HILA. El dinero
  originalmente pagado por MP puede convertirse en crédito nuevo si la solución
  elegida es saldo, sujeto a la política. Las devoluciones externas se limitan
  al cobro comprobado, y su financiación se concilia por separado.
- `drafts/hila_prod_saldo_fuentes.test.mjs`: ocho pruebas ejecutadas del modelo
  de referencia, incluyendo todas las particiones de centavos hasta 60.
  La regresión SQL incluida aún debe ejecutarse en PostgreSQL.
- Integración pendiente: ampliar columnas/restricciones del caso para guardar
  fuentes separadas, permitir compra solo saldo sin pago_id ficticio, incluir
  solo reembolsos externos en historial enviado al proveedor, revalidar vigencia
  al aplicar, y llamar al libro dentro de la misma transacción que aplica el
  caso. Nunca enviar a MP el importe comercial total de un pago mixto.
  La emisión de códigos nuevos debe quedar ligada a notificación segura con
  recuperación controlada. No instalar borradores ni activar ventas/saldo
  hasta completar la integración.

## Borrador de conexión al checkout
- `drafts/checkout-saldo/rpc.sql`: wrappers reservados a service_role; estado
  público sólo informa si se habilitó la función. La consulta devuelve la
  separación comercial/externa; no devuelve el código.
- Copias candidatas de Pages API, Edge pagos/webhook, y web de reserva bajo
  `drafts/checkout-saldo/`. No reemplazan los archivos que se despliegan hoy.
  La consulta y creación con saldo usan Turnstile, origen estricto, límites de
  tamaño, correo y código de alta entropía; Cloudflare debe tener el binding de
  rate limit `HILA_PROD_SALDO_RATE_LIMIT` antes de habilitar. Dos interruptores
  `HILA_PROD_SALDO_READY` independientes y el de BD siguen apagados.
- No guardar código en sessionStorage, URL, logs ni analítica. Se conserva sólo
  el identificador de intento y el importe esperado de saldo, para recuperar
  el intento sin permitir cobrar el total por error.
- Diez escenarios mock ejecutados para Edge de pagos: pago normal, mixto,
  totalidad con saldo sin llamadas MP, verificación de intento, financiación a
  24 cuotas, diferencia incorrecta, orden expirada y controles de acceso.
  Falta verificar API/Turnstile, webhook, interfaz y SQL en entorno aislado.
- La versión actual no es instalable: conectar las cancelaciones y la emisión
  segura por Resend, actualizar las métricas/reportes y validar regresiones
  del flujo completo antes de sustituir los archivos de producción.
