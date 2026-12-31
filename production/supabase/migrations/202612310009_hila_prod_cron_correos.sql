-- HILA PROD 009: RETIRADO. NO EJECUTAR LA VERSION ANTERIOR.
-- Los permisos efectivos de los roles API sobre pg_net no permiten enviar
-- credenciales privadas en su cola. El intento de instalacion fue revertido.
-- Sustituido por production/cloudflare/hila-correos-cron.js, sin Vault ni pg_net.
select 'HILA PROD: 009 retirado; utilizar Worker Cron de Cloudflare' as resultado,
 (select ventas_habilitadas from public.hila_configuracion where id) as ventas_habilitadas,
 (select correos_habilitados from public.hila_configuracion where id) as correos_habilitados;
