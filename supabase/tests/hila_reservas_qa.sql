-- HILA-dev: prueba transaccional. NO ejecutar en producción.
-- Todo cambio de prueba se revierte con rollback; el resultado final es de lectura.
begin;
do $$
declare
  ids uuid[];
  c jsonb;
  r jsonb;
  solicitud uuid := gen_random_uuid();
  otra uuid := gen_random_uuid();
  bloqueada boolean;
begin
  if exists(select 1 from public.reservas) or exists(select 1 from public.salidas where venta_habilitada) then
    raise exception 'QA requiere proyecto vacío y ventas deshabilitadas';
  end if;
  select array_agg(id order by id) into ids from public.salidas where experiencia_id in ('vf','col');
  c := public.hila_cotizar(ids,2);
  if (c->>'subtotal_centavos')::integer<>2180000 or (c->>'descuento_centavos')::integer<>109000
     or (c->>'total_centavos')::integer<>2071000 or (c->>'reservable')::boolean then
    raise exception 'Error: cotización o estado de ventas';
  end if;
  bloqueada := false;
  begin
    perform public.hila_crear_reserva_prueba(solicitud,ids,2,'cliente@example.test');
  exception when sqlstate 'P0001' then
    bloqueada := true;
  end;
  if not bloqueada then raise exception 'Error: venta deshabilitada aceptada'; end if;
  -- Sólo visible dentro de esta transacción; al final se revierte.
  update public.salidas set venta_habilitada=true, capacidad=2 where id=any(ids);
  r := public.hila_crear_reserva_prueba(solicitud,ids,2,'cliente@example.test');
  if r->>'estado'<>'pendiente' or (r->>'total_centavos')::integer<>2071000 then
    raise exception 'Error: reserva pendiente';
  end if;
  r := public.hila_crear_reserva_prueba(solicitud,ids,2,'cliente@example.test');
  if not (r->>'reintento')::boolean then raise exception 'Error: solicitud duplicada'; end if;
  bloqueada := false;
  begin
    perform public.hila_crear_reserva_prueba(otra,ids,1,'otro@example.test');
  exception when sqlstate 'P0001' then
    bloqueada := true;
  end;
  if not bloqueada then raise exception 'Error: cupo agotado aceptado'; end if;
  if (select count(*) from public.reservas)<>1 or (select count(*) from public.detalle_reserva)<>2
     or exists(select 1 from public.pagos) or exists(select 1 from public.participantes) then
    raise exception 'Error: datos inesperados';
  end if;
end $$;
rollback;
select 'QA completada: cambios revertidos' as resultado,
  (select count(*) from public.reservas) as reservas,
  (select count(*) from public.pagos) as pagos,
  (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
