-- HILA PROD 009: programación privada de correo. No activa ventas ni correos.
begin;
do $preflight$
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and not ventas_habilitadas and not registro_habilitado and not correos_habilitados)
 or exists(select 1 from public.reservas) or exists(select 1 from public.hila_correos_prod)
 or to_regprocedure('public.hila_reclamar_correo_prod()') is null then raise exception 'Instalar en Hila-prod cerrado despues de 008'; end if;
end $preflight$;
create extension if not exists pg_cron with schema pg_catalog;
create extension if not exists pg_net with schema extensions;
grant usage on schema cron to postgres;
grant all privileges on all tables in schema cron to postgres;
-- Vault es administrado por Supabase. No se incluye ninguna clave en Git.
do $vault$
begin
 if to_regclass('vault.decrypted_secrets') is null then raise exception 'Activa Vault en Supabase antes de instalar 009'; end if;
 if not exists(select 1 from vault.secrets where name='hila_prod_correos_cron_key') then
  perform vault.create_secret(replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-',''),'hila_prod_correos_cron_key','HILA PROD: autentica exclusivamente el despachador programado de correos');
 end if;
end $vault$;
-- pg_net mantiene temporalmente las cabeceras en su cola. Los roles de API
-- no deben poder consultar la cola ni el resultado, ni leer secretos de Vault.
revoke all on table vault.secrets,vault.decrypted_secrets,net.http_request_queue,net._http_response from public,anon,authenticated,service_role;

create function public.hila_cron_correos_prod(p_prueba boolean default false)
returns bigint language plpgsql security definer set search_path='' as $fn$
declare k text; solicitud bigint;
begin
 if p_prueba is null then return null; end if;
 if not p_prueba then
  if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and correos_habilitados and registro_habilitado) then return null; end if;
  -- Evita llamadas vacías y evita insistir en eventos que no pueden enviarse.
  if not exists(select 1 from public.hila_correos_prod q where q.estado='pendiente'
   and public.hila_correo_reserva_elegible_prod(q.reserva_id)
   and (q.tipo='compra_confirmada' or exists(select 1 from public.hila_correos_prod x where x.reserva_id=q.reserva_id and x.tipo='compra_confirmada' and x.estado='aceptado'))) then return null; end if;
 else
  -- El diagnóstico manual solo se permite antes de la apertura.
  if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and not correos_habilitados and not ventas_habilitadas) then return null; end if;
 end if;
 select decrypted_secret into k from vault.decrypted_secrets where name='hila_prod_correos_cron_key';
 if k is null or k !~ '^[a-f0-9]{64}$' then return null; end if;
 select net.http_post(
  url:='https://dcuegwerwfqvyfievtcy.supabase.co/functions/v1/hila-correos-prod',
  headers:=jsonb_build_object('Content-Type','application/json','x-hila-correos-cron-key',k),
  body:=jsonb_build_object('accion',case when p_prueba then 'diagnostico_cron' else 'despachar' end),
  timeout_milliseconds:=30000
 ) into solicitud;
 return solicitud;
end $fn$;
revoke all on function public.hila_cron_correos_prod(boolean) from public,anon,authenticated,service_role;

do $regresion$
declare r text;
begin
 foreach r in array array['anon','authenticated','service_role'] loop
  if has_function_privilege(r,'public.hila_cron_correos_prod(boolean)','EXECUTE')
   or has_table_privilege(r,'vault.decrypted_secrets','SELECT')
   or has_table_privilege(r,'net.http_request_queue','SELECT')
   then raise exception 'Privilegios de cron inesperados: %',r; end if;
 end loop;
 -- No hay llamadas de red reales en esta prueba.
 if public.hila_cron_correos_prod(false) is not null then raise exception 'El cron no respeta el cierre'; end if;
end $regresion$;
-- Una llamada por minuto como maximo; con los interruptores cerrados no llama
-- a la Edge Function. El segundo interruptor sigue en el servidor Edge.
select cron.schedule('hila-prod-correos','* * * * *',$job$select public.hila_cron_correos_prod(false);$job$);
commit;
select 'HILA PROD: cron de correos instalado; despacho cerrado' as resultado,
 (select ventas_habilitadas from public.hila_configuracion where id) as ventas_habilitadas,
 (select correos_habilitados from public.hila_configuracion where id) as correos_habilitados,
 (select count(*) from cron.job where jobname='hila-prod-correos' and active) as tareas_programadas,
 (select count(*) from vault.secrets where name='hila_prod_correos_cron_key') as claves_en_vault;
