# Cesiones HILA — candidato no desplegado

Se conserva la clave comercial (reserva, salida y número) y se crea una identidad individual de reemplazo sólo para esa salida. El token de registro se guarda únicamente como hash. Permiso de cancelaciones para gestión; permiso de fichas para acceso a información de salud. No se emite saldo ni reembolso ni cambia el cupo.

**Estado:** revisión local y pruebas simuladas de proxy; la regresión PL/pgSQL no se ha ejecutado contra PostgreSQL ni Supabase. No ejecutar la migración hasta revisar especialmente compatibilidad de las funciones de registro, reportes, privacidad y cancelaciones. El interruptor nuevo inicia apagado. No hay cambios en producción.

La regresión incluida utiliza sólo registros ficticios y revierte el subbloque antes del commit; no invoca Mercado Pago ni Resend. Después de validarla, desplegar la Edge Function de registro, verificar vistas Manager y Mi aventura y habilitar explícitamente. Se recomienda validar además una reserva con saldo HILA, su cancelación tras cesión, revocación del consentimiento de la ficha y expiración del enlace.

Limitaciones del candidato: una cesión por lugar; renovación del enlace sólo antes de que el reemplazo termine el registro; hora real de salida se registra al solicitar la cesión. Para una reserva cedida se suspenden las notificaciones automáticas antiguas de registro/grupo (no las confirmaciones de compra o cancelación); la invitación del sustituto se comparte por WhatsApp. Debe revisarse este comportamiento antes del lanzamiento.
