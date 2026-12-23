-- Prueba SQL en Hila-dev; no contacta al proveedor. Todo se revierte.
begin;
do $$
declare
  id1 uuid:=gen_random_uuid(); id2 uuid:=gen_random_uuid();
  ord text:='ORDTSTQA'||upper(replace(gen_random_uuid()::text,'-',''));
  ids uuid[]; c jsonb; x jsonb; monto integer; bloqueado boolean;
begin
  select array_agg(id order by id) into ids from public.salidas where experiencia_id in ('vf','col');
  c:=public.hila_preparar_checkout_prueba(id1,ids,2);
  monto:=(c->'cotizacion'->>'total_centavos')::integer;
  if monto is distinct from 2071000 or c->'cotizacion'->>'descuento_pct' is distinct from '5'
    or c->'cotizacion'->>'reservable' is distinct from 'false' then raise exception 'Cotización incorrecta'; end if;
  if exists(select 1 from public.reservas where id=id1) then raise exception 'Reserva previa al pago'; end if;
  x:=public.hila_preparar_checkout_prueba(id1,array[ids[2],ids[1]],2);
  if x->>'reintento' is distinct from 'true' or x->'cotizacion' is distinct from c->'cotizacion' then
    raise exception 'Cotización no idempotente';
  end if;
  bloqueado:=false;
  begin perform public.hila_preparar_checkout_prueba(id1,ids,3);
  exception when sqlstate '22023' then bloqueado:=true; end;
  if not bloqueado then raise exception 'Cambio de cantidad aceptado'; end if;
  bloqueado:=false;
  begin perform public.hila_confirmar_checkout_prueba(id1,ord,monto);
  exception when sqlstate '22023' then bloqueado:=true; end;
  if not bloqueado then raise exception 'Orden sin vínculo aceptada'; end if;
  bloqueado:=false;
  begin perform public.hila_vincular_checkout_prueba(id1,ord,monto-1);
  exception when sqlstate '22023' then bloqueado:=true; end;
  if not bloqueado then raise exception 'Importe incorrecto aceptado'; end if;
  perform public.hila_vincular_checkout_prueba(id1,ord,monto);
  perform public.hila_preparar_checkout_prueba(id2,ids,1);
  bloqueado:=false;
  begin perform public.hila_vincular_checkout_prueba(id2,ord,1035500);
  exception when sqlstate '22023' then bloqueado:=true; end;
  if not bloqueado then raise exception 'Orden duplicada aceptada'; end if;
  x:=public.hila_confirmar_checkout_prueba(id1,ord,monto);
  if x->>'reserva_creada' is distinct from 'true' or x->>'registro_participantes' is distinct from '2'
    or (select count(*) from public.participantes where reserva_id=id1 and estado='pendiente')<>2
    or (select count(*) from public.detalle_reserva where reserva_id=id1)<>2
    or not exists(select 1 from public.pagos where reserva_id=id1 and monto_centavos=monto and estado='aprobado') then
    raise exception 'Registro de selección múltiple incorrecto';
  end if;
  x:=public.hila_confirmar_checkout_prueba(id1,ord,monto);
  if x->>'reintento' is distinct from 'true' or x->>'reserva_creada' is distinct from 'false'
    or (select count(*) from public.pagos where reserva_id=id1)<>1 then
    raise exception 'Reserva duplicada';
  end if;
  if exists(select 1 from public.salidas where venta_habilitada) then raise exception 'Ventas abiertas'; end if;
end $$;
rollback;
select 'QA checkout múltiple: cambios revertidos' as resultado,
  (select count(*) from public.intentos_checkout_qa) as intentos_checkout,
  (select count(*) from public.reservas where es_prueba) as reservas_prueba,
  (select count(*) from public.participantes where estado='completado') as completados,
  (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
