-- Ejecutar únicamente en Hila-dev vacío. Todo se revierte al final.
begin;
do $$
declare
  intento uuid := gen_random_uuid();
  orden text := 'ORDTSTQA' || upper(replace(gen_random_uuid()::text,'-',''));
  otra_orden text := 'ORDTSTQA' || upper(replace(gen_random_uuid()::text,'-',''));
  salida uuid;
  r jsonb;
  c jsonb;
  bloqueado boolean;
begin
  if exists(select 1 from public.reservas) or exists(select 1 from public.pagos)
    or exists(select 1 from public.participantes) or exists(select 1 from public.salidas where venta_habilitada) then
    raise exception 'QA requiere proyecto vacío con ventas cerradas';
  end if;
  select id into strict salida from public.salidas where experiencia_id='kay';
  bloqueado:=false;
  begin
    perform public.hila_registrar_pago_prueba(intento,orden,99999);
  exception when sqlstate '22023' then bloqueado:=true;
  end;
  if not bloqueado then raise exception 'Importe incorrecto aceptado'; end if;
  r:=public.hila_registrar_pago_prueba(intento,orden,100000);
  if r->>'estado' <> 'pagada' or (r->>'reserva_creada') is distinct from 'true'
    or (r->>'formularios_habilitados') is distinct from 'false' then
    raise exception 'Registro inicial incorrecto';
  end if;
  r:=public.hila_registrar_pago_prueba(intento,orden,100000);
  if (r->>'reintento') is distinct from 'true' or (r->>'reserva_creada') is distinct from 'false' then
    raise exception 'Reintento no reconocido';
  end if;
  bloqueado:=false;
  begin
    perform public.hila_registrar_pago_prueba(intento,otra_orden,100000);
  exception when sqlstate '22023' then bloqueado:=true;
  end;
  if not bloqueado then raise exception 'Intento duplicado aceptado'; end if;
  bloqueado:=false;
  begin
    perform public.hila_registrar_pago_prueba(gen_random_uuid(),orden,100000);
  exception when sqlstate '22023' then bloqueado:=true;
  end;
  if not bloqueado then raise exception 'Orden duplicada aceptada'; end if;
  if (select count(*) from public.reservas where es_prueba and estado='pagada')<>1
    or (select count(*) from public.detalle_reserva)<>1
    or (select count(*) from public.pagos where estado='aprobado' and monto_centavos=100000)<>1
    or (select count(*) from public.participantes where estado='pendiente' and nombre is null)<>1
    or exists(select 1 from public.fichas_salud) or exists(select 1 from public.contactos_emergencia) then
    raise exception 'Registros de prueba inesperados';
  end if;
  c:=public.hila_cotizar(array[salida],1);
  if (c->'salidas'->0->>'lugares_disponibles')::integer is distinct from
    (select capacidad from public.salidas where id=salida) or (c->>'reservable') is distinct from 'false' then
    raise exception 'QA afectó disponibilidad o ventas';
  end if;
end $$;
rollback;
select 'QA completada: cambios revertidos' as resultado,
  (select count(*) from public.reservas) as reservas,
  (select count(*) from public.pagos) as pagos,
  (select count(*) from public.participantes) as participantes,
  (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
