-- HILA-dev. Outbox de los tres correos transaccionales, exclusivamente QA.
-- No envía correos, no modifica reservas existentes, no habilita ventas.
begin;
do $$ begin perform public.hila_checkout_qa_bloquear(); end $$;

create table if not exists public.correos_qa (
 id uuid primary key default gen_random_uuid(),
 reserva_id uuid not null references public.reservas(id),
 tipo text not null check(tipo in ('compra_confirmada','registro_individual','grupo_listo')),
 numero integer not null check(numero between 0 and 6),
 estado text not null default 'pendiente' check(estado in ('pendiente','enviando','enviado','revision')),
 creado_en timestamptz not null default clock_timestamp(),
 reclamado_en timestamptz,
 finalizado_en timestamptz,
 proveedor_id text,
 unique(reserva_id,tipo,numero),
 check((tipo='registro_individual' and numero between 1 and 6) or (tipo<>'registro_individual' and numero=0))
);
alter table public.correos_qa enable row level security;
revoke all on table public.correos_qa from public,anon,authenticated,service_role;

-- El operador puede materializar los correos de UNA reserva QA previamente confirmada.
-- Los disparadores usan la misma función de forma automática; la clave única evita duplicados.
create or replace function public.hila_preparar_correos_qa(p_reserva_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v public.intentos_checkout_qa%rowtype; n integer; completos integer;
begin
 perform public.hila_checkout_qa_bloquear();
 select * into v from public.intentos_checkout_qa where id=p_reserva_id and confirmado_en is not null;
 if not found or not exists(select 1 from public.reservas where id=p_reserva_id and es_prueba and estado='pagada' and cantidad=v.cantidad and total_centavos=v.total_centavos)
   or (select count(*) from public.pagos where reserva_id=p_reserva_id)<>1
   or not exists(select 1 from public.pagos where reserva_id=p_reserva_id and estado='aprobado' and referencia_proveedor=v.orden_id and monto_centavos=v.total_centavos and verificado_en is not null) then
   return jsonb_build_object('ok',false);
 end if;
 select count(*),count(*) filter(where estado='completado') into n,completos from public.participantes where reserva_id=p_reserva_id;
 if n<>v.cantidad then return jsonb_build_object('ok',false); end if;
 insert into public.correos_qa(reserva_id,tipo,numero) values(p_reserva_id,'compra_confirmada',0) on conflict do nothing;
 insert into public.correos_qa(reserva_id,tipo,numero) select p_reserva_id,'registro_individual',numero from public.participantes where reserva_id=p_reserva_id and estado='completado' on conflict do nothing;
 if completos=n then
   insert into public.correos_qa(reserva_id,tipo,numero) values(p_reserva_id,'grupo_listo',0) on conflict do nothing;
 end if;
 return jsonb_build_object('ok',true,'ambiente','prueba','cantidad',n,'completos',completos,
  'pendientes',(select count(*) from public.correos_qa where reserva_id=p_reserva_id and estado='pendiente'),
  'enviados',(select count(*) from public.correos_qa where reserva_id=p_reserva_id and estado='enviado'),
  'revision',(select count(*) from public.correos_qa where reserva_id=p_reserva_id and estado in ('revision','enviando')));
end $$;

create or replace function public.hila_evento_correo_qa()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 -- No envía a red dentro de la transacción de reserva o registro.
 if tg_table_name='intentos_checkout_qa' then
   if old.confirmado_en is null and new.confirmado_en is not null then perform public.hila_preparar_correos_qa(new.id); end if;
 elsif tg_table_name='participantes' then
   if old.estado is distinct from 'completado' and new.estado='completado'
     and exists(select 1 from public.intentos_checkout_qa where id=new.reserva_id and confirmado_en is not null) then
     perform public.hila_preparar_correos_qa(new.reserva_id);
   end if;
 end if;
 return new;
end $$;
drop trigger if exists hila_correos_checkout_qa on public.intentos_checkout_qa;
create trigger hila_correos_checkout_qa after update of confirmado_en on public.intentos_checkout_qa for each row execute function public.hila_evento_correo_qa();
drop trigger if exists hila_correos_participante_qa on public.participantes;
create trigger hila_correos_participante_qa after update of estado on public.participantes for each row execute function public.hila_evento_correo_qa();

-- Reserva exactamente un envío. Nunca reintenta de forma automática un envío incierto.
create or replace function public.hila_reclamar_correo_qa(p_reserva_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare e public.correos_qa%rowtype; r public.reservas%rowtype; v_estado jsonb; nombres jsonb;
begin
 v_estado:=public.hila_preparar_correos_qa(p_reserva_id);
 if v_estado->>'ok' is distinct from 'true' then return jsonb_build_object('ok',false); end if;
 -- Límite conservador de QA. El cliente de Resend aplica además el límite de su cuenta.
 if (select count(*) from public.correos_qa where reclamado_en>=clock_timestamp()-interval '24 hours')>=20 then
   return jsonb_build_object('ok',false,'limite_qa',true);
 end if;
 select * into e from public.correos_qa where reserva_id=p_reserva_id and estado='pendiente'
 order by case tipo when 'compra_confirmada' then 1 when 'registro_individual' then 2 else 3 end,numero limit 1 for update skip locked;
 if not found then return jsonb_build_object('ok',true,'sin_pendientes',true); end if;
 update public.correos_qa set estado='enviando',reclamado_en=clock_timestamp() where id=e.id;
 select * into r from public.reservas where id=p_reserva_id;
 select coalesce(jsonb_agg(x.nombre order by x.nombre),'[]'::jsonb) into nombres
 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias x on x.id=s.experiencia_id where d.reserva_id=p_reserva_id;
 -- No devuelve destinatarios, perfiles médicos, contactos ni credenciales.
 return jsonb_build_object('ok',true,'ambiente','prueba','evento_id',e.id,'reserva_id',p_reserva_id,'tipo',e.tipo,'numero',e.numero,'cantidad',r.cantidad,'total_centavos',r.total_centavos,'experiencias',nombres);
end $$;

create or replace function public.hila_finalizar_correo_qa(p_evento_id uuid,p_aceptado boolean,p_proveedor_id text)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if p_aceptado is null or (p_aceptado and (p_proveedor_id is null or p_proveedor_id !~ '^[A-Za-z0-9_-]{1,100}$')) then
   return jsonb_build_object('ok',false);
 end if;
 update public.correos_qa set estado=case when p_aceptado then 'enviado' else 'revision' end,
 finalizado_en=clock_timestamp(),proveedor_id=case when p_aceptado then p_proveedor_id else null end where id=p_evento_id and estado='enviando';
 return jsonb_build_object('ok',found);
end $$;

revoke all on function public.hila_evento_correo_qa() from public,anon,authenticated,service_role;
revoke all on function public.hila_preparar_correos_qa(uuid) from public,anon,authenticated,service_role;
revoke all on function public.hila_reclamar_correo_qa(uuid) from public,anon,authenticated,service_role;
revoke all on function public.hila_finalizar_correo_qa(uuid,boolean,text) from public,anon,authenticated,service_role;
grant execute on function public.hila_preparar_correos_qa(uuid),public.hila_reclamar_correo_qa(uuid),public.hila_finalizar_correo_qa(uuid,boolean,text) to service_role;

-- Prueba integrada temporal: una reserva de dos participantes genera 1 + 2 + 1 eventos.
-- No llama a Resend ni a Mercado Pago; revierte la reserva, los registros y la outbox.
do $$
declare rid uuid:=gen_random_uuid(); salida uuid; orden text:='ORDTSTCORREO'||upper(replace(gen_random_uuid()::text,'-','')); q jsonb; monto integer; p uuid; tok text; e jsonb; revertido boolean:=false;
begin
 if has_table_privilege('anon','public.correos_qa','SELECT,INSERT,UPDATE,DELETE') or has_table_privilege('authenticated','public.correos_qa','SELECT,INSERT,UPDATE,DELETE') or has_table_privilege('service_role','public.correos_qa','SELECT,INSERT,UPDATE,DELETE') then raise exception 'Permisos directos no permitidos'; end if;
 if has_function_privilege('anon','public.hila_reclamar_correo_qa(uuid)','EXECUTE') or has_function_privilege('authenticated','public.hila_reclamar_correo_qa(uuid)','EXECUTE') or not has_function_privilege('service_role','public.hila_reclamar_correo_qa(uuid)','EXECUTE') then raise exception 'Permisos de despacho incorrectos'; end if;
 begin
  select id into salida from public.salidas order by id limit 1;
  q:=public.hila_preparar_checkout_prueba(rid,array[salida],2); monto:=(q->'cotizacion'->>'total_centavos')::integer;
  perform public.hila_vincular_checkout_prueba(rid,orden,monto);perform public.hila_confirmar_checkout_prueba(rid,orden,monto);
  if (select count(*) from public.correos_qa where reserva_id=rid)<>1 then raise exception 'Falta confirmación de compra'; end if;
  for p in select id from public.participantes where reserva_id=rid order by numero loop
   tok:=public.hila_emitir_acceso_prueba(p)->>'token';
   if public.hila_completar_participante_prueba(tok)->>'ok' is distinct from 'true' then raise exception 'Registro temporal falló'; end if;
  end loop;
  perform public.hila_preparar_correos_qa(rid);perform public.hila_preparar_correos_qa(rid);
  if (select count(*) from public.correos_qa where reserva_id=rid)<>4 or (select count(*) from public.correos_qa where reserva_id=rid and tipo='grupo_listo')<>1 then raise exception 'Eventos incorrectos o duplicados'; end if;
  e:=public.hila_reclamar_correo_qa(rid);
  if e->>'tipo' is distinct from 'compra_confirmada' or public.hila_finalizar_correo_qa((e->>'evento_id')::uuid,true,'fixture_qa')->>'ok' is distinct from 'true'
    or public.hila_finalizar_correo_qa((e->>'evento_id')::uuid,true,'fixture_qa')->>'ok' is distinct from 'false' then raise exception 'Reclamo/finalización incorrectos'; end if;
  raise exception using errcode='Z0002',message='Rollback prueba outbox QA';
 exception when sqlstate 'Z0002' then revertido:=true; end;
 if not revertido or exists(select 1 from public.correos_qa where reserva_id=rid) or exists(select 1 from public.reservas where id=rid) then raise exception 'No se revirtió la prueba'; end if;
end $$;
commit;
select 'Cola de correos QA instalada; prueba integrada revertida' as resultado,
 (select count(*) from public.correos_qa) as correos_qa,
 (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
