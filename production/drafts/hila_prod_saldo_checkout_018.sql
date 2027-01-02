-- BORRADOR DE INTEGRACION 018: NO EJECUTAR.
-- Sin permisos externos; requiere integración de checkout, registro, correos,
-- Manager y cancelaciones mixtas antes de promover a migration.
-- Las funciones separadas mantienen intacta la ruta normal de Mercado Pago.
begin;
create function public.hila_saldo_preparar_checkout_interno_prod(p_intento_id uuid,p_salidas uuid[],p_cantidad integer,p_nombre text,p_correo text,p_total_esperado integer,p_codigo text,p_saldo_esperado integer)
returns jsonb language plpgsql volatile set search_path='' as $fn$
declare i public.hila_checkout_intentos%rowtype; a public.hila_saldo_aplicaciones_prod%rowtype; s public.hila_saldos_prod%rowtype; p jsonb; q jsonb; disponible bigint; esperado integer;
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and ventas_habilitadas and saldos_habilitados)
 or p_intento_id is null or p_codigo is null or p_codigo !~ '^[a-f0-9]{64}$' or p_saldo_esperado is null or p_saldo_esperado<=0 or p_total_esperado is null or p_saldo_esperado>p_total_esperado then
 return jsonb_build_object('ok',false,'error','Saldo no disponible.'); end if;
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Checkout requiere READ COMMITTED'; end if;
 perform pg_advisory_xact_lock(hashtextextended('hila-prod-checkout:'||p_intento_id::text,0));
 select * into i from public.hila_checkout_intentos where id=p_intento_id for update;
 if found then
  select * into a from public.hila_saldo_aplicaciones_prod where intento_id=i.id;
  if not found or a.estado not in ('retenido','consumido') or a.importe_centavos<>p_saldo_esperado then return jsonb_build_object('ok',false,'error','Intento previo no compatible con saldo.'); end if;
  p:=public.hila_preparar_checkout_prod(p_intento_id,p_salidas,p_cantidad,p_nombre,p_correo,p_total_esperado);
  if p->>'ok' is distinct from 'true' then return p; end if;
  q:=public.hila_saldo_retener_interno_prod(p_intento_id,p_codigo,p_saldo_esperado);
  if q->>'ok' is distinct from 'true' then return q; end if;
  return p||jsonb_build_object('saldo_aplicado_centavos',p_saldo_esperado,'importe_mp_centavos',p_total_esperado-p_saldo_esperado);
 end if;
 begin
  p:=public.hila_preparar_checkout_prod(p_intento_id,p_salidas,p_cantidad,p_nombre,p_correo,p_total_esperado);
  if p->>'ok' is distinct from 'true' then return p; end if;
  perform 1 from public.hila_checkout_intentos where id=p_intento_id for update;
  select * into s from public.hila_saldos_prod where codigo_hash=sha256(convert_to(p_codigo,'UTF8')) for update;
  if not found or s.expira_en<=clock_timestamp() then raise exception using errcode='PZ018',message='SALDO_NO_DISPONIBLE'; end if;
  disponible:=public.hila_saldo_importe_disponible_interno_prod(s.id);
  esperado:=least(disponible,p_total_esperado)::integer;
  if esperado<=0 or esperado is distinct from p_saldo_esperado then raise exception using errcode='PZ018',message='SALDO_NO_DISPONIBLE'; end if;
  q:=public.hila_saldo_retener_interno_prod(p_intento_id,p_codigo,p_saldo_esperado);
  if q->>'ok' is distinct from 'true' then raise exception using errcode='PZ018',message='SALDO_NO_DISPONIBLE'; end if;
  return p||jsonb_build_object('saldo_aplicado_centavos',p_saldo_esperado,'importe_mp_centavos',p_total_esperado-p_saldo_esperado);
 exception when sqlstate 'PZ018' then
  -- Revierte la reserva/apartado si no se puede retener saldo.
  return jsonb_build_object('ok',false,'error','Saldo no disponible. Vuelve a cotizar.');
 end;
end $fn$;

-- ID interno prefijado SALDO-, nunca se envía al proveedor; representa exclusivamente
-- una confirmación cubierta al 100% por el libro. No crea fila de pagos de Mercado Pago.
create function public.hila_saldo_confirmar_total_interno_prod(p_intento_id uuid)
returns jsonb language plpgsql volatile set search_path='' as $fn$
declare i public.hila_checkout_intentos%rowtype; r public.reservas%rowtype; a public.hila_saldo_aplicaciones_prod%rowtype; n integer; x jsonb;
begin
 select * into i from public.hila_checkout_intentos where id=p_intento_id for update;
 if not found then return jsonb_build_object('ok',false,'error','Intento inexistente.'); end if;
 select * into strict r from public.reservas where id=i.reserva_id for update;
 select * into a from public.hila_saldo_aplicaciones_prod where intento_id=i.id;
 if not found or a.importe_centavos<>r.total_centavos then return jsonb_build_object('ok',false,'error','Saldo insuficiente.'); end if;
 if i.estado='confirmado' and i.orden_id='SALDO-'||i.id::text and a.estado='consumido' then
 return jsonb_build_object('ok',true,'reintento',true,'reserva_id',r.id,'estado_reserva',r.estado); end if;
 if i.estado<>'preparado' or i.orden_id is not null or r.estado<>'pendiente' or a.estado<>'retenido' or exists(select 1 from public.pagos where reserva_id=r.id)
 or exists(select 1 from public.participantes where reserva_id=r.id) or exists(select 1 from public.hila_lugares where reserva_id=r.id) then
 return jsonb_build_object('ok',false,'error','Estado requiere revision.'); end if;
 perform 1 from public.salidas where id=any(i.salidas) order by id for update;
 select count(*) into n from public.detalle_reserva d where d.reserva_id=r.id and d.salida_id=any(i.salidas) and d.cantidad=r.cantidad;
 if n<>cardinality(i.salidas) or n<>(select count(*) from public.detalle_reserva where reserva_id=r.id)
 or exists(select 1 from public.salidas where id=any(i.salidas) and public.hila_ocupacion(id)>capacidad) then
 return jsonb_build_object('ok',false,'error','Inventario inconsistente; mantener apartado y revisar.'); end if;
 insert into public.participantes(reserva_id,cantidad_reserva,numero) select r.id,r.cantidad,g from generate_series(1,r.cantidad) g;
 insert into public.hila_lugares(reserva_id,salida_id,numero) select r.id,d.salida_id,p.numero from public.detalle_reserva d cross join public.participantes p where d.reserva_id=r.id and p.reserva_id=r.id;
 update public.reservas set estado='pagada',pagada_en=clock_timestamp() where id=r.id;
 update public.hila_checkout_intentos set estado='confirmado',orden_id='SALDO-'||i.id::text,actualizado_en=clock_timestamp() where id=i.id;
 x:=public.hila_saldo_finalizar_interno_prod(i.id,'consumido');
 if x->>'estado' is distinct from 'consumido' then raise exception 'Saldo no liquidado'; end if;
 return jsonb_build_object('ok',true,'reintento',false,'reserva_id',r.id,'estado_reserva','pagada','participantes',r.cantidad,'lugares',r.cantidad*cardinality(i.salidas));
end $fn$;

create function public.hila_saldo_asociar_orden_interno_prod(p_intento_id uuid,p_orden_id text,p_referencia text,p_monto_centavos integer)
returns jsonb language plpgsql set search_path='' as $fn$
declare i public.hila_checkout_intentos%rowtype; r public.reservas%rowtype; a public.hila_saldo_aplicaciones_prod%rowtype;
begin
 if p_orden_id is null or p_orden_id !~ '^ORD[A-Z0-9]{1,64}$' or p_orden_id like 'ORDTST%' then
  return jsonb_build_object('ok',false,'error','Orden no valida para produccion.');
 end if;
 select * into i from public.hila_checkout_intentos where id=p_intento_id for update;
 if not found then return jsonb_build_object('ok',false,'error','Intento inexistente.'); end if;
 select * into strict r from public.reservas where id=i.reserva_id for update;
 select * into a from public.hila_saldo_aplicaciones_prod where intento_id=i.id;
 if not found or a.estado not in ('retenido','consumido') or a.importe_centavos>=r.total_centavos then return jsonb_build_object('ok',false,'error','Saldo no disponible para pago mixto.'); end if;
 if p_referencia is distinct from i.referencia_externa or p_monto_centavos is distinct from r.total_centavos-a.importe_centavos
 or (i.orden_id is not null and i.orden_id is distinct from p_orden_id)
 or i.estado not in ('preparado','orden_creada','confirmado') then
   return jsonb_build_object('ok',false,'error','Orden no coincide con la reserva.');
 end if;
 if i.orden_id=p_orden_id then return jsonb_build_object('ok',true,'reintento',true,'estado',i.estado); end if;
 if i.estado<>'preparado' or r.estado<>'pendiente' then return jsonb_build_object('ok',false,'error','Estado incompatible.'); end if;
 update public.hila_checkout_intentos set orden_id=p_orden_id,estado='orden_creada',actualizado_en=clock_timestamp() where id=i.id;
 return jsonb_build_object('ok',true,'reintento',false,'estado','orden_creada');
exception when unique_violation then return jsonb_build_object('ok',false,'error','Orden ya asociada a otro intento.');
end $fn$;

create function public.hila_saldo_confirmar_pago_interno_prod(
 p_intento_id uuid,p_orden_id text,p_pago_id text,p_referencia text,
 p_importe_centavos integer,p_pagado_cliente_centavos bigint,p_mensualidades integer,p_tarjeta_credito boolean
) returns jsonb language plpgsql set search_path='' as $fn$
declare i public.hila_checkout_intentos%rowtype; r public.reservas%rowtype; pago public.pagos%rowtype; n integer; a public.hila_saldo_aplicaciones_prod%rowtype; finalizado jsonb;
begin
 if p_orden_id is null or p_orden_id !~ '^ORD[A-Z0-9]{1,64}$' or p_orden_id like 'ORDTST%'
 or p_pago_id is null or p_pago_id !~ '^PAY[A-Z0-9]{1,64}$' or p_pago_id like 'PAYTST%'
 or p_importe_centavos is null or p_importe_centavos<=0
 or p_pagado_cliente_centavos is null or p_pagado_cliente_centavos<p_importe_centavos
 or p_pagado_cliente_centavos>2147483647 or p_tarjeta_credito is null
 or (p_mensualidades is not null and p_mensualidades not between 1 and 120)
 or (p_pagado_cliente_centavos>p_importe_centavos and
  not (p_tarjeta_credito is true and p_mensualidades is not null and p_mensualidades between 2 and 24))
 then return jsonb_build_object('ok',false,'error','Datos de conciliacion incompatibles.'); end if;
 select * into i from public.hila_checkout_intentos where id=p_intento_id for update;
 if not found then return jsonb_build_object('ok',false,'error','Intento inexistente.'); end if;
 select * into strict r from public.reservas where id=i.reserva_id for update;
 select * into a from public.hila_saldo_aplicaciones_prod where intento_id=i.id;
 if not found or a.estado not in ('retenido','consumido') or a.importe_centavos>=r.total_centavos then return jsonb_build_object('ok',false,'error','Saldo no disponible para pago mixto.'); end if;
 if i.orden_id is distinct from p_orden_id or i.referencia_externa is distinct from p_referencia
 or r.total_centavos-a.importe_centavos is distinct from p_importe_centavos or r.moneda<>'MXN' then
  return jsonb_build_object('ok',false,'error','Pago no corresponde a la reserva.');
 end if;
 if i.estado='confirmado' then
  select * into pago from public.pagos where reserva_id=r.id and referencia_proveedor=p_pago_id and orden_proveedor=p_orden_id;
  if not found or a.estado<>'consumido' or pago.monto_centavos<>p_importe_centavos or pago.pagado_cliente_centavos is distinct from p_pagado_cliente_centavos
  or pago.mensualidades is distinct from p_mensualidades or pago.tarjeta_credito is distinct from p_tarjeta_credito then
   return jsonb_build_object('ok',false,'error','Conciliacion ya registrada con otros datos; revisar.');
  end if;
  -- Nunca volver a confirmar ni recrear cupos tras una devolución posterior.
  return jsonb_build_object('ok',true,'reintento',true,'reserva_id',r.id,'estado_reserva',r.estado);
 end if;
 if a.estado<>'retenido' or i.estado<>'orden_creada' or r.estado<>'pendiente' or exists(select 1 from public.pagos where reserva_id=r.id)
 or exists(select 1 from public.participantes where reserva_id=r.id) or exists(select 1 from public.hila_lugares where reserva_id=r.id)
 then return jsonb_build_object('ok',false,'error','Estado requiere revision manual.'); end if;
 -- El apartado ya cuenta como ocupado; la confirmación no aumenta el cupo.
 perform 1 from public.salidas where id=any(i.salidas) order by id for update;
 select count(*) into n from public.detalle_reserva d where d.reserva_id=r.id and d.salida_id=any(i.salidas) and d.cantidad=r.cantidad;
 if n<>cardinality(i.salidas) or n<>(select count(*) from public.detalle_reserva where reserva_id=r.id)
 or exists(select 1 from public.salidas where id=any(i.salidas) and public.hila_ocupacion(id)>capacidad)
 then return jsonb_build_object('ok',false,'error','Inventario inconsistente; mantener apartado y revisar.'); end if;
 insert into public.pagos(reserva_id,proveedor,referencia_proveedor,orden_proveedor,estado,monto_centavos,moneda,verificado_en,pagado_cliente_centavos,mensualidades,tarjeta_credito)
 values(r.id,'mercado_pago',p_pago_id,p_orden_id,'aprobado',p_importe_centavos,'MXN',clock_timestamp(),p_pagado_cliente_centavos,p_mensualidades,p_tarjeta_credito);
 insert into public.participantes(reserva_id,cantidad_reserva,numero)
 select r.id,r.cantidad,g from generate_series(1,r.cantidad) as a(g);
 insert into public.hila_lugares(reserva_id,salida_id,numero)
 select r.id,d.salida_id,p.numero from public.detalle_reserva d cross join public.participantes p
 where d.reserva_id=r.id and p.reserva_id=r.id;
 update public.reservas set estado='pagada',pagada_en=clock_timestamp() where id=r.id;
 update public.hila_checkout_intentos set estado='confirmado',actualizado_en=clock_timestamp() where id=i.id;
 finalizado:=public.hila_saldo_finalizar_interno_prod(i.id,'consumido');
 if finalizado->>'estado' is distinct from 'consumido' then raise exception 'Saldo no liquidado'; end if;
 return jsonb_build_object('ok',true,'reintento',false,'reserva_id',r.id,'estado_reserva','pagada','participantes',r.cantidad,'lugares',r.cantidad*cardinality(i.salidas));
exception when unique_violation then
 return jsonb_build_object('ok',false,'error','Identificador de pago ya registrado; revisar.');
end $fn$;

create function public.hila_saldo_liberar_checkout_interno_prod(
 p_intento_id uuid,p_orden_id text,p_referencia text,p_monto_centavos integer,p_estado_terminal text
) returns jsonb language plpgsql set search_path='' as $fn$
declare i public.hila_checkout_intentos%rowtype; r public.reservas%rowtype; estado_final text; a public.hila_saldo_aplicaciones_prod%rowtype; finalizado jsonb;
begin
 if p_estado_terminal is null or p_estado_terminal not in ('canceled','expired') or p_orden_id is null
 or p_orden_id !~ '^ORD[A-Z0-9]{1,64}$' or p_orden_id like 'ORDTST%' then
  return jsonb_build_object('ok',false,'error','Estado terminal no comprobable.');
 end if;
 estado_final := case when p_estado_terminal='expired' then 'expirada' else 'cancelada' end;
 select * into i from public.hila_checkout_intentos where id=p_intento_id for update;
 if not found then return jsonb_build_object('ok',false,'error','Intento inexistente.'); end if;
 select * into strict r from public.reservas where id=i.reserva_id for update;
 select * into a from public.hila_saldo_aplicaciones_prod where intento_id=i.id;
 if not found or a.estado not in ('retenido','liberado') or a.importe_centavos>=r.total_centavos then return jsonb_build_object('ok',false,'error','Saldo no disponible.'); end if;
 if i.orden_id is distinct from p_orden_id or i.referencia_externa is distinct from p_referencia
 or r.total_centavos-a.importe_centavos is distinct from p_monto_centavos then return jsonb_build_object('ok',false,'error','Orden no coincide.'); end if;
 if exists(select 1 from public.pagos where reserva_id=r.id) or exists(select 1 from public.participantes where reserva_id=r.id)
 or exists(select 1 from public.hila_lugares where reserva_id=r.id) then
  return jsonb_build_object('ok',false,'error','Existe actividad de pago o registro; no liberar.');
 end if;
 if i.estado='liberado' then
  if a.estado<>'liberado' or i.estado_terminal_mp is distinct from p_estado_terminal or r.estado is distinct from estado_final
  then return jsonb_build_object('ok',false,'error','Estado terminal contradictorio.'); end if;
  return jsonb_build_object('ok',true,'reintento',true,'lugares_liberados',0);
 end if;
 if a.estado<>'retenido' or i.estado<>'orden_creada' or r.estado<>'pendiente' then return jsonb_build_object('ok',false,'error','Estado no liberable.'); end if;
 perform 1 from public.salidas where id=any(i.salidas) order by id for update;
 update public.reservas set estado=estado_final where id=r.id;
 update public.hila_checkout_intentos set estado='liberado',estado_terminal_mp=p_estado_terminal,liberado_en=clock_timestamp(),actualizado_en=clock_timestamp() where id=i.id;
 finalizado:=public.hila_saldo_finalizar_interno_prod(i.id,'liberado');
 if finalizado->>'estado' is distinct from 'liberado' then raise exception 'Saldo no liberado'; end if;
 return jsonb_build_object('ok',true,'reintento',false,'lugares_liberados',r.cantidad*cardinality(i.salidas));
end $fn$;
-- Restricciones de exposición: ninguna de las funciones está conectada a Edge/Manager.
revoke all on function public.hila_saldo_preparar_checkout_interno_prod(uuid,uuid[],integer,text,text,integer,text,integer),
 public.hila_saldo_confirmar_total_interno_prod(uuid),public.hila_saldo_asociar_orden_interno_prod(uuid,text,text,integer),
 public.hila_saldo_confirmar_pago_interno_prod(uuid,text,text,text,integer,bigint,integer,boolean),
 public.hila_saldo_liberar_checkout_interno_prod(uuid,text,text,integer,text) from public,anon,authenticated,service_role;
commit;
