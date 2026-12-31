-- HILA PROD 010: estado de apertura y corrección de elegibilidad para paquetes.
-- No abre ventas, registro ni correos; no realiza solicitudes externas.
begin;
do $preflight$
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and not ventas_habilitadas and not registro_habilitado and not correos_habilitados)
 or exists(select 1 from public.reservas) or exists(select 1 from public.hila_correos_prod)
 or to_regprocedure('public.hila_correo_reserva_elegible_prod(uuid)') is null then raise exception 'Instalar 010 en Hila-prod cerrado y despues de 008'; end if;
end $preflight$;

-- Una persona puede tener un lugar POR experiencia. No confundir el numero
-- de lugares con el numero de personas cuando se compra un paquete.
create or replace function public.hila_correo_reserva_elegible_prod(p_reserva_id uuid)
returns boolean language sql stable security definer set search_path='' as $fn$
 select exists(select 1 from public.hila_configuracion where id and ambiente='produccion')
 and exists(select 1 from public.reservas r join public.hila_checkout_intentos i on i.reserva_id=r.id and i.estado='confirmado'
 join public.pagos p on p.reserva_id=r.id and p.orden_proveedor=i.orden_id
 where r.id=p_reserva_id and r.estado='pagada' and p.estado='aprobado' and p.verificado_en is not null and p.monto_centavos=r.total_centavos
 and (select count(*) from public.detalle_reserva d where d.reserva_id=r.id) between 1 and 4
 and not exists(select 1 from public.detalle_reserva d where d.reserva_id=r.id
  and (select count(*) from public.hila_lugares l where l.reserva_id=r.id and l.salida_id=d.salida_id and l.estado='activo')<>r.cantidad)
 and (select count(*) from public.participantes x where x.reserva_id=r.id)=r.cantidad);
$fn$;

-- RPC publico de solo lectura, sin datos privados ni credenciales.
create function public.hila_estado_checkout_prod()
returns jsonb language sql stable security definer set search_path='' as $fn$
 select jsonb_build_object('ok',true,'ambiente','produccion',
  'ventas_habilitadas',coalesce((select ventas_habilitadas and registro_habilitado and correos_habilitados from public.hila_configuracion where id and ambiente='produccion'),false));
$fn$;
revoke all on function public.hila_estado_checkout_prod() from public,anon,authenticated,service_role;
grant execute on function public.hila_estado_checkout_prod() to anon,authenticated,service_role;
revoke all on function public.hila_correo_reserva_elegible_prod(uuid) from public,anon,authenticated,service_role;

do $regresion$
declare fecha date; v uuid; w uuid; i uuid:=gen_random_uuid(); rid uuid; ref text; o text; pay text; x jsonb; marca text;
begin
 if public.hila_estado_checkout_prod()->>'ventas_habilitadas' is distinct from 'false' then raise exception 'Checkout no cerrado'; end if;
 begin
  select d::date into fecha from generate_series(((clock_timestamp() at time zone 'America/Mexico_City')::date+365)::timestamp,((clock_timestamp() at time zone 'America/Mexico_City')::date+730)::timestamp,interval '1 day') d
   where not exists(select 1 from public.salidas s where (s.experiencia_id='vf' and s.fecha_salida=d::date) or (s.experiencia_id='col' and s.fecha_salida=d::date+7)) order by d limit 1;
  if fecha is null then raise exception 'Sin fecha para regresion'; end if;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,capacidad,precio_centavos,estado_publicacion,venta_habilitada) values('vf',fecha,fecha,2,580000,'abierta',true) returning id into v;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,capacidad,precio_centavos,estado_publicacion,venta_habilitada) values('col',fecha+7,fecha+7,2,510000,'abierta',true) returning id into w;
  update public.hila_configuracion set ventas_habilitadas=true,registro_habilitado=true,registro_version='REGRESION-010' where id;
  if public.hila_estado_checkout_prod()->>'ventas_habilitadas' is distinct from 'false' then raise exception 'Falta bloquear por correo'; end if;
  x:=public.hila_preparar_checkout_prod(i,array[v,w],2,'Comprador ficticio','test@example.invalid',2071000);
  if x->>'ok' is distinct from 'true' then raise exception 'Paquete no preparado'; end if;
  rid:=(x->>'reserva_id')::uuid;ref:=x->>'referencia_externa';o:='ORDREG'||upper(replace(i::text,'-',''));pay:='PAYREG'||upper(replace(i::text,'-',''));
  x:=public.hila_asociar_orden_prod(i,o,ref,2071000);if x->>'ok' is distinct from 'true' then raise exception 'Vinculo fallo'; end if;
  x:=public.hila_confirmar_pago_prod(i,o,pay,ref,2071000,2071000,1,true);if x->>'ok' is distinct from 'true' then raise exception 'Pago fallo'; end if;
  if (select count(*) from public.hila_lugares where reserva_id=rid)<>4
   or not public.hila_correo_reserva_elegible_prod(rid)
   or (select count(*) from public.hila_correos_prod where reserva_id=rid and tipo='compra_confirmada')<>1 then raise exception 'Paquete sin evento de correo'; end if;
  update public.hila_configuracion set correos_habilitados=true where id;
  if public.hila_estado_checkout_prod()->>'ventas_habilitadas' is distinct from 'true' then raise exception 'Estado de apertura incorrecto'; end if;
  x:=public.hila_reclamar_correo_prod();
  if x->>'tipo' is distinct from 'compra_confirmada' or jsonb_array_length(x->'experiencias')<>2 or x->>'token_organizador' is null then raise exception 'Correo de paquete no reclamado'; end if;
  raise exception using errcode='PZ010',message='ROLLBACK_REGRESION_010';
 exception when sqlstate 'PZ010' then
  get stacked diagnostics marca=message_text;
  if marca<>'ROLLBACK_REGRESION_010' then raise; end if;
 end;
 if exists(select 1 from public.hila_configuracion where ventas_habilitadas or registro_habilitado or correos_habilitados)
 or exists(select 1 from public.reservas) or exists(select 1 from public.hila_correos_prod) then raise exception 'Regresion no revertida'; end if;
end $regresion$;
commit;
select 'HILA PROD: checkout preparado; paquete de correos OK' as resultado,
 (select ventas_habilitadas from public.hila_configuracion where id) as ventas_habilitadas,
 (select correos_habilitados from public.hila_configuracion where id) as correos_habilitados,
 (select count(*) from public.reservas) as reservas,
 (select count(*) from public.hila_correos_prod) as correos;
