-- QA only. Reconcile linked dynamic checkout orders, never release by elapsed time alone.
begin;
select public.hila_checkout_qa_bloquear();
create extension if not exists pg_cron;
create extension if not exists pg_net with schema extensions;
do $$
declare k text; a text; e text;
begin
 select decrypted_secret into strict k from vault.decrypted_secrets where name='hila_checkout_reconciliacion_key';
 select decrypted_secret into strict a from vault.decrypted_secrets where name='hila_correos_auto_anon';
 select decrypted_secret into strict e from vault.decrypted_secrets where name='hila_correos_auto_key';
 if k is null or length(k)<32 or length(k)>256 or k=e or a is null or a !~ '^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$' then
  raise exception 'Configura la clave exclusiva de conciliación y el anon legacy de Vault';
 end if;
end $$;

alter table public.hila_checkout_dinamico_intentos_qa
 add column if not exists orden_vinculada_en timestamptz,
 add column if not exists ultima_conciliacion_en timestamptz;
-- Existing bound orders get a full grace window when installing, not a retroactive cancellation.
update public.hila_checkout_dinamico_intentos_qa d set orden_vinculada_en=clock_timestamp()
 from public.intentos_checkout_qa i where i.id=d.id and i.orden_id is not null and d.orden_vinculada_en is null;
create or replace function public.hila_checkout_marcar_vinculo_qa()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if old.orden_id is null and new.orden_id is not null then
  update public.hila_checkout_dinamico_intentos_qa set orden_vinculada_en=clock_timestamp() where id=new.id and orden_vinculada_en is null;
 end if;
 return new;
end $$;
revoke all on function public.hila_checkout_marcar_vinculo_qa() from public,anon,authenticated,service_role;
drop trigger if exists hila_checkout_marcar_vinculo_qa on public.intentos_checkout_qa;
create trigger hila_checkout_marcar_vinculo_qa after update of orden_id on public.intentos_checkout_qa
 for each row execute function public.hila_checkout_marcar_vinculo_qa();

create or replace function public.hila_checkout_reconciliar_tomar_qa()
returns jsonb language plpgsql security definer set search_path='' as $$
declare rid uuid; vinculado timestamptz;
begin
 perform public.hila_checkout_qa_bloquear();
 select i.id,d.orden_vinculada_en into rid,vinculado from public.intentos_checkout_qa i
 join public.hila_checkout_dinamico_intentos_qa d on d.id=i.id
 where i.confirmado_en is null and i.orden_id is not null and d.liberado_en is null
  and d.orden_vinculada_en is not null
  and (d.ultima_conciliacion_en is null or d.ultima_conciliacion_en<=clock_timestamp()-interval '90 seconds')
 order by d.ultima_conciliacion_en nulls first,d.orden_vinculada_en,i.id
 limit 1 for update of d skip locked;
 if not found then return jsonb_build_object('ok',true,'ambiente','prueba','sin_pendientes',true); end if;
 update public.hila_checkout_dinamico_intentos_qa set ultima_conciliacion_en=clock_timestamp() where id=rid;
 return jsonb_build_object('ok',true,'ambiente','prueba','intento_id',rid,
  'cancelable',vinculado<=clock_timestamp()-interval '15 minutes');
end $$;
revoke all on function public.hila_checkout_reconciliar_tomar_qa() from public,anon,authenticated,service_role;
grant execute on function public.hila_checkout_reconciliar_tomar_qa() to service_role;

create or replace function public.hila_checkout_reconciliar_tick_qa()
returns bigint language plpgsql security definer set search_path='' as $$
declare k text; a text; req bigint;
begin
 perform public.hila_checkout_qa_bloquear();
 if not exists(select 1 from public.intentos_checkout_qa i join public.hila_checkout_dinamico_intentos_qa d on d.id=i.id
 where i.confirmado_en is null and i.orden_id is not null and d.liberado_en is null and d.orden_vinculada_en is not null
 and (d.ultima_conciliacion_en is null or d.ultima_conciliacion_en<=clock_timestamp()-interval '90 seconds')) then return null; end if;
 select decrypted_secret into strict k from vault.decrypted_secrets where name='hila_checkout_reconciliacion_key';
 select decrypted_secret into strict a from vault.decrypted_secrets where name='hila_correos_auto_anon';
 if k is null or length(k)<32 or length(k)>256 or a is null or a !~ '^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$' then raise exception 'Credenciales de conciliación QA incorrectas'; end if;
 select net.http_post(
  url:='https://unzkrabfiwbwovsjsbyj.supabase.co/functions/v1/hila-verificar-checkout-qa',
  headers:=jsonb_build_object('Content-Type','application/json','apikey',a,'Authorization','Bearer '||a,'x-hila-checkout-reconciliacion-key',k),
  body:=jsonb_build_object('accion','conciliar'),timeout_milliseconds:=55000
 ) into req;return req;
end $$;
revoke all on function public.hila_checkout_reconciliar_tick_qa() from public,anon,authenticated,service_role;
select cron.schedule('hila-checkout-reconciliar-qa','* * * * *','select public.hila_checkout_reconciliar_tick_qa();');
do $$
begin
 if has_function_privilege('anon','public.hila_checkout_reconciliar_tomar_qa()','EXECUTE')
 or has_function_privilege('authenticated','public.hila_checkout_reconciliar_tick_qa()','EXECUTE')
 or not has_function_privilege('service_role','public.hila_checkout_reconciliar_tomar_qa()','EXECUTE')
 or (select count(*) from cron.job where jobname='hila-checkout-reconciliar-qa' and active)<>1
 or exists(select 1 from public.salidas where venta_habilitada)
 or exists(select 1 from public.reservas where not es_prueba) then raise exception 'Conciliación QA no aislada'; end if;
end $$;
commit;
select 'Conciliación automática QA activada. Sin ventas reales.' as resultado,
 (select count(*) from cron.job where jobname='hila-checkout-reconciliar-qa' and active) as tareas_conciliacion,
 (select count(*) from public.intentos_checkout_qa i left join public.hila_checkout_dinamico_intentos_qa d on d.id=i.id where i.confirmado_en is null and d.liberado_en is null and i.orden_id is null) as intentos_sin_orden_revision,
 (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
