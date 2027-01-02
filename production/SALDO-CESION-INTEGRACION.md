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
- Pendiente decisión comercial: si una compra realizada con saldo se cancela después
  de la fecha de vencimiento del crédito original, no se debe reiniciar la vigencia
  ni convertir ese crédito a efectivo automáticamente. Definir si cabe excepción
  cuando HILA cancela antes de activar.
