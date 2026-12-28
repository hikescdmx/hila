-- HILA QA: automatic dispatch of the existing transactional email outbox.
-- Only new QA reservations after activation; no historical backlog, no real customers.
-- Prerequisite: Vault secrets hila_correos_auto_key and hila_correos_auto_anon.
-- Also deploy updated hila-correos-qa with HILA_CORREOS_AUTO_KEY.
begin;
select public.hila_checkout_qa_bloquear();
create extension if not exists pg_cron;
create extension if not exists pg_net with schema extensions;

do $$
declare k text; a text;
begin
 select decrypted_secret into strict k from vault.decrypted_secrets where name='hila_correos_auto_key';
 select decrypted_secret into strict a from vault.decrypted_secrets where name='hila_correos_auto_anon';
 if k is null or length(k)<32 or length(k)>256 or a is null or a !~ '^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$' then
  raise exception 'Configura las dos credenciales de Vault antes de activar el despacho QA';
 end if;
end $$;

create table if not exists public.hila_correos_auto_control_qa(
 singleton boolean primary key default true check(singleton),
 activo_desde timestamptz not null default clock_timestamp()
);
alter table public.hila_correos_auto_control_qa enable row level security;
revoke all on public.hila_correos_auto_control_qa from public,anon,authenticated,service_role;
insert into public.hila_correos_auto_control_qa(singleton) values(true) on conflict do nothing;

create or replace function public.hila_correos_auto_siguiente_qa()
returns jsonb language plpgsql security definer set search_path='' as $$
declare rid uuid;
begin
 perform public.hila_checkout_qa_bloquear();
 -- Retain the same conservative cap used by hila_reclamar_correo_qa.
 if (select count(*) from public.correos_qa where reclamado_en>=clock_timestamp()-interval '24 hours')>=20 then
  return jsonb_build_object('ok',true,'ambiente','prueba','sin_pendientes',true,'limite_qa',true);
 end if;
 select e.reserva_id into rid
 from public.correos_qa e
 join public.intentos_checkout_qa i on i.id=e.reserva_id
 join public.reservas r on r.id=e.reserva_id
 join public.hila_correos_auto_control_qa c on c.singleton
 where e.estado='pendiente' and i.confirmado_en>=c.activo_desde
  and r.es_prueba and r.estado='pagada'
  and r.cantidad=i.cantidad and r.total_centavos=i.total_centavos
  and exists(select 1 from public.pagos p where p.reserva_id=r.id and p.estado='aprobado' and p.referencia_proveedor=i.orden_id and p.monto_centavos=i.total_centavos and p.verificado_en is not null)
 order by e.creado_en,e.id limit 1;
 if not found then
  return jsonb_build_object('ok',true,'ambiente','prueba','sin_pendientes',true);
 end if;
 return jsonb_build_object('ok',true,'ambiente','prueba','reserva_id',rid);
end $$;
revoke all on function public.hila_correos_auto_siguiente_qa() from public,anon,authenticated,service_role;
grant execute on function public.hila_correos_auto_siguiente_qa() to service_role;

create or replace function public.hila_correos_auto_tick_qa()
returns bigint language plpgsql security definer set search_path='' as $$
declare next jsonb; k text; a text; req bigint;
begin
 next:=public.hila_correos_auto_siguiente_qa();
 if next->>'sin_pendientes'='true' then return null; end if;
 if next->>'ok' is distinct from 'true' or next->>'ambiente' is distinct from 'prueba' then return null; end if;
 select decrypted_secret into strict k from vault.decrypted_secrets where name='hila_correos_auto_key';
 select decrypted_secret into strict a from vault.decrypted_secrets where name='hila_correos_auto_anon';
 if k is null or length(k)<32 or length(k)>256 or a is null or a !~ '^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$' then raise exception 'Credenciales de despacho QA no válidas'; end if;
 -- The dedicated key only permits dispatch, never data access or arbitrary recipients.
 select net.http_post(
  url:='https://unzkrabfiwbwovsjsbyj.supabase.co/functions/v1/hila-correos-qa',
  headers:=jsonb_build_object('Content-Type','application/json','apikey',a,'Authorization','Bearer '||a,'x-hila-correos-auto-key',k),
  body:=jsonb_build_object('accion','despachar'),
  timeout_milliseconds:=55000
 ) into req;
 return req;
end $$;
revoke all on function public.hila_correos_auto_tick_qa() from public,anon,authenticated,service_role;

-- Keep existing manual sender, trigger outbox and deduplication in place.
-- On each tick, no network request if no eligible pending event or the QA cap is exhausted.
select cron.schedule('hila-correos-auto-qa','* * * * *','select public.hila_correos_auto_tick_qa();');

do $$
begin
 if has_function_privilege('anon','public.hila_correos_auto_siguiente_qa()','EXECUTE')
  or has_function_privilege('authenticated','public.hila_correos_auto_tick_qa()','EXECUTE')
  or not has_function_privilege('service_role','public.hila_correos_auto_siguiente_qa()','EXECUTE')
  or exists(select 1 from public.salidas where venta_habilitada)
  or exists(select 1 from public.reservas where not es_prueba) then
   raise exception 'Verificación de aislamiento QA falló';
 end if;
 if (select count(*) from cron.job where jobname='hila-correos-auto-qa' and active)<>1 then raise exception 'Cron QA no activado'; end if;
end $$;
commit;
select 'Correos automáticos QA activados. Sin ventas reales.' as resultado,
 (select activo_desde from public.hila_correos_auto_control_qa where singleton) as desde,
 (select count(*) from cron.job where jobname='hila-correos-auto-qa' and active) as tareas_activas,
 (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
