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
