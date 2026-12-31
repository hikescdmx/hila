-- HILA PROD 008: cola privada de tres correos transaccionales.
-- No hace solicitudes a Resend, no abre ventas ni permite enviar todavía.
begin;
do $preflight$
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and not ventas_habilitadas and not registro_habilitado)
 or exists(select 1 from public.reservas) or exists(select 1 from public.participantes)
 or to_regprocedure('public.hila_emitir_acceso_organizador_prod(uuid)') is null
 then raise exception 'Instalar 008 exclusivamente en Hila-prod despues de 007, con ventas cerradas y sin reservas'; end if;
end $preflight$;

alter table public.hila_configuracion add column correos_habilitados boolean not null default false;
create table public.hila_correos_prod (
 id uuid primary key default gen_random_uuid(),
 reserva_id uuid not null references public.reservas(id),
 tipo text not null check(tipo in ('compra_confirmada','registro_individual','grupo_listo')),
 numero integer not null check(numero between 0 and 6),
 estado text not null default 'pendiente' check(estado in ('pendiente','enviando','aceptado','revision','cancelado')),
 creado_en timestamptz not null default clock_timestamp(),
 reclamado_en timestamptz,
 finalizado_en timestamptz,
 proveedor_id text unique,
 unique(reserva_id,tipo,numero),
 check((tipo='registro_individual' and numero between 1 and 6) or (tipo<>'registro_individual' and numero=0))
);
create index hila_correos_prod_pendientes_idx on public.hila_correos_prod(creado_en,id) where estado='pendiente';
alter table public.hila_correos_prod enable row level security;
revoke all on table public.hila_correos_prod from public,anon,authenticated,service_role;

-- Estado comercial verificado, independientemente del interruptor de envio.
create function public.hila_correo_reserva_elegible_prod(p_reserva_id uuid)
returns boolean language sql stable security definer set search_path='' as $fn$
 select exists(select 1 from public.hila_configuracion where id and ambiente='produccion')
 and exists(select 1 from public.reservas r join public.hila_checkout_intentos i on i.reserva_id=r.id and i.estado='confirmado'
 join public.pagos p on p.reserva_id=r.id and p.orden_proveedor=i.orden_id
 where r.id=p_reserva_id and r.estado='pagada' and p.estado='aprobado' and p.verificado_en is not null and p.monto_centavos=r.total_centavos
 and (select count(*) from public.hila_lugares l where l.reserva_id=r.id and l.estado='activo')=r.cantidad
 and (select count(*) from public.participantes x where x.reserva_id=r.id)=r.cantidad);
$fn$;

create function public.hila_preparar_correos_prod(p_reserva_id uuid)
returns void language plpgsql security definer set search_path='' as $fn$
begin
 if not public.hila_correo_reserva_elegible_prod(p_reserva_id) then return; end if;
 insert into public.hila_correos_prod(reserva_id,tipo,numero) values(p_reserva_id,'compra_confirmada',0) on conflict do nothing;
 insert into public.hila_correos_prod(reserva_id,tipo,numero)
 select p_reserva_id,'registro_individual',p.numero from public.participantes p where p.reserva_id=p_reserva_id and p.estado='completado' on conflict do nothing;
 if not exists(select 1 from public.participantes where reserva_id=p_reserva_id and estado<>'completado') then
  insert into public.hila_correos_prod(reserva_id,tipo,numero) values(p_reserva_id,'grupo_listo',0) on conflict do nothing;
 end if;
end $fn$;

create function public.hila_evento_correo_prod()
returns trigger language plpgsql security definer set search_path='' as $fn$
begin
 if tg_table_name='reservas' then perform public.hila_preparar_correos_prod(new.id);
 else perform public.hila_preparar_correos_prod(new.reserva_id); end if;
 return new;
end $fn$;
-- Todos los cambios se materializan dentro de la misma transaccion. Si una
-- conciliacion se revierte, sus eventos de correo se revierten tambien.
create trigger hila_correo_intento_prod after update of estado on public.hila_checkout_intentos for each row when (new.estado='confirmado') execute function public.hila_evento_correo_prod();
create trigger hila_correo_reserva_prod after update of estado on public.reservas for each row when (new.estado='pagada') execute function public.hila_evento_correo_prod();
create trigger hila_correo_pago_prod after insert or update on public.pagos for each row when (new.estado='aprobado') execute function public.hila_evento_correo_prod();
create trigger hila_correo_registro_prod after update of estado on public.participantes for each row when (new.estado='completado') execute function public.hila_evento_correo_prod();
create trigger hila_correo_lugar_prod after insert on public.hila_lugares for each row execute function public.hila_evento_correo_prod();
create trigger hila_correo_participante_nuevo_prod after insert on public.participantes for each row execute function public.hila_evento_correo_prod();

-- Unicamente el despachador privado podra reclamar un evento. El token del
-- organizador se crea una sola vez al reclamar la compra; no se guarda en la cola.
-- El correo de grupo listo recuerda el enlace original, sin revocarlo.
create function public.hila_reclamar_correo_prod()
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare eid uuid; e public.hila_correos_prod%rowtype; r public.reservas%rowtype; destinatario text; nombres jsonb; enlace jsonb;
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and correos_habilitados and registro_habilitado) then return jsonb_build_object('ok',false,'deshabilitado',true); end if;
 perform pg_advisory_xact_lock(44800831);
 -- Limite interno conservador; independiente de la cuota vigente del proveedor.
 if (select count(*) from public.hila_correos_prod where reclamado_en>=clock_timestamp()-interval '24 hours')>=70 then return jsonb_build_object('ok',false,'limite',true); end if;
 select q.id into eid from public.hila_correos_prod q join public.reservas v on v.id=q.reserva_id
 where q.estado='pendiente' and public.hila_correo_reserva_elegible_prod(v.id)
 and (q.tipo='compra_confirmada' or exists(select 1 from public.hila_correos_prod x where x.reserva_id=q.reserva_id and x.tipo='compra_confirmada' and x.estado='aceptado'))
 order by q.creado_en,case q.tipo when 'compra_confirmada' then 1 when 'registro_individual' then 2 else 3 end,q.numero,q.id limit 1 for update of v skip locked;
 if eid is null then return jsonb_build_object('ok',true,'sin_pendientes',true); end if;
 select * into e from public.hila_correos_prod where id=eid and estado='pendiente' for update;
 if not found or not public.hila_correo_reserva_elegible_prod(e.reserva_id) then return jsonb_build_object('ok',true,'sin_pendientes',true); end if;
 select * into strict r from public.reservas where id=e.reserva_id;
 if e.tipo='registro_individual' then
  select p.correo into destinatario from public.participantes p where p.reserva_id=r.id and p.numero=e.numero and p.estado='completado';
 else destinatario:=r.correo_comprador; end if;
 if destinatario is null or char_length(destinatario) not between 5 and 254 or destinatario !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then
  update public.hila_correos_prod set estado='revision',finalizado_en=clock_timestamp() where id=e.id;
  return jsonb_build_object('ok',false,'revision',true);
 end if;
 select coalesce(jsonb_agg(x.nombre order by s.fecha_salida,x.nombre),'[]'::jsonb) into nombres
 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias x on x.id=s.experiencia_id where d.reserva_id=r.id;
 if e.tipo='compra_confirmada' then
  enlace:=public.hila_emitir_acceso_organizador_prod(r.id);
  if enlace->>'ok' is distinct from 'true' then return jsonb_build_object('ok',false,'deshabilitado',true); end if;
 end if;
 update public.hila_correos_prod set estado='enviando',reclamado_en=clock_timestamp() where id=e.id;
 return jsonb_build_object('ok',true,'ambiente','produccion','evento_id',e.id,'reserva_id',r.id,'tipo',e.tipo,'numero',e.numero,'cantidad',r.cantidad,'total_centavos',r.total_centavos,
 'experiencias',nombres,'destinatario',destinatario,'token_organizador',enlace->>'token');
end $fn$;

create function public.hila_finalizar_correo_prod(p_evento_id uuid,p_aceptado boolean,p_proveedor_id text)
returns jsonb language plpgsql security definer set search_path='' as $fn$
begin
 if p_aceptado is null or (p_aceptado and (p_proveedor_id is null or p_proveedor_id !~ '^[A-Za-z0-9_-]{1,100}$')) then return jsonb_build_object('ok',false); end if;
 update public.hila_correos_prod set estado=case when p_aceptado then 'aceptado' else 'revision' end,
 finalizado_en=clock_timestamp(),proveedor_id=case when p_aceptado then p_proveedor_id else null end where id=p_evento_id and estado='enviando';
 return jsonb_build_object('ok',found);
end $fn$;

create function public.hila_diagnostico_correos_prod()
returns jsonb language sql stable security definer set search_path='' as $fn$
 select jsonb_build_object('ok',true,'ambiente','produccion','correos_habilitados',(select correos_habilitados from public.hila_configuracion where id),
 'pendientes',(select count(*) from public.hila_correos_prod where estado='pendiente'),
 'aceptados',(select count(*) from public.hila_correos_prod where estado='aceptado'),
 'revision',(select count(*) from public.hila_correos_prod where estado in ('revision','enviando')));
$fn$;

revoke all on function public.hila_correo_reserva_elegible_prod(uuid),public.hila_preparar_correos_prod(uuid),public.hila_evento_correo_prod(),public.hila_reclamar_correo_prod(),public.hila_finalizar_correo_prod(uuid,boolean,text),public.hila_diagnostico_correos_prod() from public,anon,authenticated,service_role;
grant execute on function public.hila_reclamar_correo_prod(),public.hila_finalizar_correo_prod(uuid,boolean,text),public.hila_diagnostico_correos_prod() to service_role;

-- Regresion transaccional: no se contacta Mercado Pago ni Resend.
do $regresion$
declare fecha date; v uuid; i uuid:=gen_random_uuid(); rid uuid; ref text; o text; pay text; x jsonb; org text; tok text; eid uuid; marca text; n integer;
 perfil jsonb:='{"nombre":"Persona ficticia","apellido":"Regresion","correo":"participante@example.invalid","celular":"0000000000","mayor":true,"privacidad":true,"salud":true,"emergencia":true,"marketing":false,"fotos":false,"seguro":false,"experiencia":"primera_vez","condicion":"regular","padecimientos":"","alergias":"","altura":null,"peso":null,"sangre":"desconocido","contacto_nombre":"Contacto ficticio","contacto_celular":"0000000001","version":"REGRESION-008"}'::jsonb;
begin
 if has_table_privilege('service_role','public.hila_correos_prod','SELECT,INSERT,UPDATE,DELETE') or has_table_privilege('authenticated','public.hila_correos_prod','SELECT,INSERT,UPDATE,DELETE')
 or has_function_privilege('anon','public.hila_reclamar_correo_prod()','EXECUTE') or has_function_privilege('authenticated','public.hila_reclamar_correo_prod()','EXECUTE')
 or not has_function_privilege('service_role','public.hila_reclamar_correo_prod()','EXECUTE') then raise exception 'Permisos de correo incorrectos'; end if;
 if public.hila_reclamar_correo_prod()->>'deshabilitado' is distinct from 'true' then raise exception 'Despacho no bloqueado'; end if;
 begin
  select d::date into fecha from generate_series(((clock_timestamp() at time zone 'America/Mexico_City')::date+365)::timestamp,((clock_timestamp() at time zone 'America/Mexico_City')::date+730)::timestamp,interval '1 day') d
  where not exists(select 1 from public.salidas s where s.experiencia_id='vf' and s.fecha_salida=d::date) order by d limit 1;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,capacidad,precio_centavos,estado_publicacion,venta_habilitada)
  values('vf',fecha,fecha,2,580000,'abierta',true) returning id into v;
  update public.hila_configuracion set ventas_habilitadas=true,registro_habilitado=true,registro_version='REGRESION-008' where id;
  x:=public.hila_preparar_checkout_prod(i,array[v],2,'Comprador ficticio','comprador@example.invalid',1160000);
  if x->>'ok' is distinct from 'true' then raise exception 'No se preparó apartado'; end if;
  rid:=(x->>'reserva_id')::uuid;ref:=x->>'referencia_externa';o:='ORDREG'||upper(replace(i::text,'-',''));pay:='PAYREG'||upper(replace(i::text,'-',''));
  x:=public.hila_asociar_orden_prod(i,o,ref,1160000);if x->>'ok' is distinct from 'true' then raise exception 'Vinculo fallo'; end if;
  if exists(select 1 from public.hila_correos_prod where reserva_id=rid) then raise exception 'Correo antes de pago'; end if;
  x:=public.hila_confirmar_pago_prod(i,o,pay,ref,1160000,1160000,1,true);if x->>'ok' is distinct from 'true' then raise exception 'Pago fallo'; end if;
  if (select count(*) from public.hila_correos_prod where reserva_id=rid and tipo='compra_confirmada')<>1 then raise exception 'Falta correo de compra'; end if;
  perform public.hila_preparar_correos_prod(rid);
  if (select count(*) from public.hila_correos_prod where reserva_id=rid)<>1 then raise exception 'Evento duplicado'; end if;
  update public.hila_configuracion set correos_habilitados=true where id;
  x:=public.hila_reclamar_correo_prod();
  if x->>'tipo' is distinct from 'compra_confirmada' or x->>'destinatario' is distinct from 'comprador@example.invalid' or x->>'token_organizador' is null then raise exception 'Compra no reclamada correctamente'; end if;
  eid:=(x->>'evento_id')::uuid;org:=x->>'token_organizador';
  if public.hila_reclamar_correo_prod()->>'sin_pendientes' is distinct from 'true' then raise exception 'Reclamo duplicado'; end if;
  if public.hila_finalizar_correo_prod(eid,true,'resend-regresion-008')->>'ok' is distinct from 'true' then raise exception 'No se finalizo'; end if;
  for n in 1..2 loop
   tok:=public.hila_emitir_invitacion_prod(org,n)->>'token';
   if public.hila_completar_perfil_prod(tok,perfil)->>'ok' is distinct from 'true' then raise exception 'Registro temporal fallo'; end if;
   if n=1 and exists(select 1 from public.hila_correos_prod where reserva_id=rid and tipo='grupo_listo') then raise exception 'Grupo prematuro'; end if;
  end loop;
  if (select count(*) from public.hila_correos_prod where reserva_id=rid)<>4 then raise exception 'Faltan correos de registro o grupo'; end if;
  x:=public.hila_reclamar_correo_prod();
  if x->>'tipo' is distinct from 'registro_individual' or x->>'destinatario' is distinct from 'participante@example.invalid' or x->>'token_organizador' is not null then raise exception 'Correo individual incorrecto'; end if;
  if public.hila_finalizar_correo_prod((x->>'evento_id')::uuid,false,null)->>'ok' is distinct from 'true' then raise exception 'No se marco revision'; end if;
  if public.hila_consultar_organizador_prod(org)->>'ok' is distinct from 'true' then raise exception 'Acceso original invalidado'; end if;
  raise exception using errcode='PZ008',message='ROLLBACK_REGRESION_008';
 exception when sqlstate 'PZ008' then
  get stacked diagnostics marca=message_text;
  if marca<>'ROLLBACK_REGRESION_008' then raise; end if;
 end;
 if exists(select 1 from public.hila_configuracion where ventas_habilitadas or registro_habilitado or correos_habilitados)
 or exists(select 1 from public.reservas) or exists(select 1 from public.hila_correos_prod) or exists(select 1 from public.hila_accesos_organizador) then raise exception 'Regresion no revertida'; end if;
end $regresion$;
commit;
select 'HILA PROD: cola de correos instalada; regresion OK' as resultado,
 (select ventas_habilitadas from public.hila_configuracion where id) as ventas_habilitadas,
 (select registro_habilitado from public.hila_configuracion where id) as registro_habilitado,
 (select correos_habilitados from public.hila_configuracion where id) as correos_habilitados,
 (select count(*) from public.hila_correos_prod) as correos;
