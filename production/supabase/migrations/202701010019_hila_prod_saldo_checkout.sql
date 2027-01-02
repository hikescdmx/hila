-- HILA PROD 019 | Motor de checkout con saldo, libro por fuente y pruebas.
-- Una sola transacción. Sin llamadas externas ni movimientos reales.
-- El saldo queda DESACTIVADO, y las rutas públicas nuevas sin permiso.
-- Ejecutar en Hila-prod únicamente, con ventas y saldo cerrados.
begin;
do $instalar$
begin
 perform 1 from public.hila_configuracion where id and ambiente='produccion' and not ventas_habilitadas and not saldos_habilitados for update;
 if not found or to_regprocedure('public.hila_saldo_emision_aplicar_interno_prod(uuid)') is null
 or to_regprocedure('public.hila_comision_reporte_prod(uuid,text,uuid,text,integer)') is null
 or exists(select 1 from public.hila_saldos_prod) or exists(select 1 from public.hila_saldo_aplicaciones_prod)
 or exists(select 1 from public.hila_cancelaciones_prod where estado in ('preparado','solicitado'))
 then raise exception 'Requiere Hila-prod con 017/018, ventas/saldo cerrados y sin casos pendientes'; end if;
end $instalar$;

-- Guardar únicamente huellas de filas y configuración para la regresión, en
-- tablas temporales de esta sesión. No se exportan datos de personas.
create temporary table hila019_preflight on commit drop as
 select (select to_jsonb(c) from public.hila_configuracion c where id) as configuracion,
  (select count(*) from public.reservas) as reservas,
  (select count(*) from public.pagos) as pagos,
  (select count(*) from public.hila_cancelaciones_prod) as cancelaciones,
  (select count(*) from public.hila_correos_prod) as correos,
  (select count(*) from public.participantes) as participantes,
  (select count(*) from public.hila_lugares) as lugares;
create temporary table hila019_elegibilidad on commit drop as
 select r.id,public.hila_registro_reserva_elegible(r.id) as registro,
 public.hila_correo_reserva_elegible_prod(r.id) as correo from public.reservas r;

-- Cotizacion privada: precio y descuentos del servidor; no retiene ni consume.
-- El futuro endpoint exigira Turnstile y limitacion de consultas antes de llamar.
create function public.hila_saldo_cotizar_interno_prod(p_salidas uuid[],p_cantidad integer,p_correo text,p_codigo text)
returns jsonb language plpgsql stable set search_path='' as $fn$
declare q jsonb; s public.hila_saldos_prod%rowtype; disponible bigint; total integer; aplicado integer;
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and ventas_habilitadas and saldos_habilitados)
 or p_codigo is null or p_codigo !~ '^[a-f0-9]{64}$'
 or p_correo is null or char_length(p_correo) not between 5 and 254 then
  return jsonb_build_object('ok',false,'error','Saldo no disponible.');
 end if;
 select v.* into s from public.hila_saldos_prod v
 join public.hila_cancelaciones_prod c on c.id=v.cancelacion_id
 join public.reservas r on r.id=c.reserva_id
 where v.codigo_hash=sha256(convert_to(p_codigo,'UTF8')) and lower(btrim(r.correo_comprador))=lower(btrim(p_correo))
 and c.estado='aplicado' and c.solicitud->>'solucion'='saldo' and c.importe_mp_centavos=0 and c.referencia_reembolso is null
 and v.expira_en>statement_timestamp();
 if not found then return jsonb_build_object('ok',false,'error','Saldo no disponible.'); end if;
 disponible:=public.hila_saldo_importe_disponible_interno_prod(s.id);
 if disponible is null or disponible<=0 then return jsonb_build_object('ok',false,'error','Saldo no disponible.'); end if;
 q:=public.hila_cotizar_dinamico(p_salidas,p_cantidad);
 if q->>'ok' is distinct from 'true' then return q; end if;
 total:=(q->>'total_centavos')::integer;
 aplicado:=least(total,disponible)::integer;
 return q||jsonb_build_object('saldo_disponible_centavos',disponible,'saldo_aplicado_centavos',aplicado,
 'importe_mp_centavos',total-aplicado,'saldo_restante_centavos',disponible-aplicado,'saldo_expira_en',s.expira_en);
end $fn$;

-- Una liquidacion mixta necesita saldo consumido y pago externo por exactamente
-- la diferencia. Una liquidacion totalmente en saldo no puede tener pago MP.
-- La validez al momento de redimir se comprueba al retener, no al consultar.
create function public.hila_reserva_liquidada_interno_prod(p_reserva_id uuid)
returns boolean language sql stable set search_path='' as $fn$
 select exists(
  select 1 from public.reservas r
  join public.hila_checkout_intentos i on i.reserva_id=r.id and i.estado='confirmado'
  left join public.hila_saldo_aplicaciones_prod a on a.intento_id=i.id
  where r.id=p_reserva_id and r.estado='pagada'
  and (
   (a.intento_id is null and exists(select 1 from public.pagos p where p.reserva_id=r.id and p.orden_proveedor=i.orden_id
    and p.estado='aprobado' and p.verificado_en is not null and p.monto_centavos=r.total_centavos))
   or (a.estado='consumido' and a.importe_centavos between 1 and r.total_centavos
    and (
     (a.importe_centavos=r.total_centavos and i.orden_id='SALDO-'||i.id::text
      and not exists(select 1 from public.pagos p where p.reserva_id=r.id))
     or (a.importe_centavos<r.total_centavos and i.orden_id ~ '^ORD[A-Z0-9]{1,64}$' and i.orden_id not like 'ORDTST%'
      and (select count(*) from public.pagos p where p.reserva_id=r.id)=1
      and exists(select 1 from public.pagos p where p.reserva_id=r.id and p.orden_proveedor=i.orden_id
       and p.estado='aprobado' and p.verificado_en is not null and p.monto_centavos=r.total_centavos-a.importe_centavos))
    ))
  ));
$fn$;

-- Conservar interruptores y condiciones de inventario/registro existentes.
create or replace function public.hila_registro_reserva_elegible(p_reserva_id uuid)
returns boolean language sql stable security definer set search_path='' as $fn$
 select exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and registro_habilitado and registro_version is not null)
 and public.hila_reserva_liquidada_interno_prod(p_reserva_id)
 and exists(select 1 from public.hila_lugares l where l.reserva_id=p_reserva_id and l.estado='activo');
$fn$;
create or replace function public.hila_correo_reserva_elegible_prod(p_reserva_id uuid)
returns boolean language sql stable security definer set search_path='' as $fn$
 select exists(select 1 from public.hila_configuracion where id and ambiente='produccion')
 and public.hila_reserva_liquidada_interno_prod(p_reserva_id)
 and exists(select 1 from public.reservas r where r.id=p_reserva_id
 and (select count(*) from public.detalle_reserva d where d.reserva_id=r.id) between 1 and 4
 and not exists(select 1 from public.detalle_reserva d where d.reserva_id=r.id
  and (select count(*) from public.hila_lugares l where l.reserva_id=r.id and l.salida_id=d.salida_id and l.estado='activo')<>r.cantidad)
 and (select count(*) from public.participantes x where x.reserva_id=r.id)=r.cantidad);
$fn$;
revoke all on function public.hila_saldo_cotizar_interno_prod(uuid[],integer,text,text),
 public.hila_reserva_liquidada_interno_prod(uuid) from public,anon,authenticated,service_role;

create function public.hila_saldo_preparar_checkout_interno_prod(p_intento_id uuid,p_salidas uuid[],p_cantidad integer,p_nombre text,p_correo text,p_total_esperado integer,p_codigo text,p_saldo_esperado integer)
returns jsonb language plpgsql volatile set search_path='' as $fn$
declare i public.hila_checkout_intentos%rowtype; a public.hila_saldo_aplicaciones_prod%rowtype; s public.hila_saldos_prod%rowtype; p jsonb; q jsonb; disponible bigint; esperado integer;
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and ventas_habilitadas and saldos_habilitados)
 or p_intento_id is null or p_codigo is null or p_codigo !~ '^[a-f0-9]{64}$' or p_saldo_esperado is null or p_saldo_esperado<=0 or p_total_esperado is null or p_saldo_esperado>p_total_esperado then
 return jsonb_build_object('ok',false,'error','Saldo no disponible.'); end if;
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Checkout requiere READ COMMITTED'; end if;
 -- Igual orden de bloqueo que el checkout sin saldo: configuracion antes de intento.
 perform 1 from public.hila_configuracion where id and ambiente='produccion' and ventas_habilitadas and saldos_habilitados for share;
 if not found then return jsonb_build_object('ok',false,'error','Saldo no disponible.'); end if;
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
 if not public.hila_reserva_liquidada_interno_prod(r.id) then raise exception 'Liquidacion inconsistente'; end if;
 perform public.hila_preparar_correos_prod(r.id);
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
 if not public.hila_reserva_liquidada_interno_prod(r.id) then raise exception 'Liquidacion inconsistente'; end if;
 perform public.hila_preparar_correos_prod(r.id);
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

-- Aislar la ruta heredada; no puede confirmar/crear/liberar un intento con saldo.
create or replace function public.hila_asociar_orden_prod(p_intento_id uuid,p_orden_id text,p_referencia text,p_monto_centavos integer)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare i public.hila_checkout_intentos%rowtype; r public.reservas%rowtype;
begin
 if p_orden_id is null or p_orden_id !~ '^ORD[A-Z0-9]{1,64}$' or p_orden_id like 'ORDTST%' then
  return jsonb_build_object('ok',false,'error','Orden no valida para produccion.');
 end if;
 select * into i from public.hila_checkout_intentos where id=p_intento_id for update;
 if not found then return jsonb_build_object('ok',false,'error','Intento inexistente.'); end if;
 select * into strict r from public.reservas where id=i.reserva_id for update;
 if exists(select 1 from public.hila_saldo_aplicaciones_prod where intento_id=i.id) then
  return jsonb_build_object('ok',false,'error','Intento con saldo; requiere conciliacion por fuente.');
 end if;

 if p_referencia is distinct from i.referencia_externa or p_monto_centavos is distinct from r.total_centavos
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

create or replace function public.hila_confirmar_pago_prod(
 p_intento_id uuid,p_orden_id text,p_pago_id text,p_referencia text,
 p_importe_centavos integer,p_pagado_cliente_centavos bigint,p_mensualidades integer,p_tarjeta_credito boolean
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare i public.hila_checkout_intentos%rowtype; r public.reservas%rowtype; pago public.pagos%rowtype; n integer;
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
 if exists(select 1 from public.hila_saldo_aplicaciones_prod where intento_id=i.id) then
  return jsonb_build_object('ok',false,'error','Intento con saldo; requiere conciliacion por fuente.');
 end if;

 if i.orden_id is distinct from p_orden_id or i.referencia_externa is distinct from p_referencia
 or r.total_centavos is distinct from p_importe_centavos or r.moneda<>'MXN' then
  return jsonb_build_object('ok',false,'error','Pago no corresponde a la reserva.');
 end if;
 if i.estado='confirmado' then
  select * into pago from public.pagos where reserva_id=r.id and referencia_proveedor=p_pago_id and orden_proveedor=p_orden_id;
  if not found or pago.monto_centavos<>p_importe_centavos or pago.pagado_cliente_centavos is distinct from p_pagado_cliente_centavos
  or pago.mensualidades is distinct from p_mensualidades or pago.tarjeta_credito is distinct from p_tarjeta_credito then
   return jsonb_build_object('ok',false,'error','Conciliacion ya registrada con otros datos; revisar.');
  end if;
  -- Nunca volver a confirmar ni recrear cupos tras una devolución posterior.
  return jsonb_build_object('ok',true,'reintento',true,'reserva_id',r.id,'estado_reserva',r.estado);
 end if;
 if i.estado<>'orden_creada' or r.estado<>'pendiente' or exists(select 1 from public.pagos where reserva_id=r.id)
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
 return jsonb_build_object('ok',true,'reintento',false,'reserva_id',r.id,'estado_reserva','pagada','participantes',r.cantidad,'lugares',r.cantidad*cardinality(i.salidas));
exception when unique_violation then
 return jsonb_build_object('ok',false,'error','Identificador de pago ya registrado; revisar.');
end $fn$;

create or replace function public.hila_liberar_checkout_prod(
 p_intento_id uuid,p_orden_id text,p_referencia text,p_monto_centavos integer,p_estado_terminal text
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare i public.hila_checkout_intentos%rowtype; r public.reservas%rowtype; estado_final text;
begin
 if p_estado_terminal is null or p_estado_terminal not in ('canceled','expired') or p_orden_id is null
 or p_orden_id !~ '^ORD[A-Z0-9]{1,64}$' or p_orden_id like 'ORDTST%' then
  return jsonb_build_object('ok',false,'error','Estado terminal no comprobable.');
 end if;
 estado_final := case when p_estado_terminal='expired' then 'expirada' else 'cancelada' end;
 select * into i from public.hila_checkout_intentos where id=p_intento_id for update;
 if not found then return jsonb_build_object('ok',false,'error','Intento inexistente.'); end if;
 select * into strict r from public.reservas where id=i.reserva_id for update;
 if exists(select 1 from public.hila_saldo_aplicaciones_prod where intento_id=i.id) then
  return jsonb_build_object('ok',false,'error','Intento con saldo; requiere conciliacion por fuente.');
 end if;

 if i.orden_id is distinct from p_orden_id or i.referencia_externa is distinct from p_referencia
 or r.total_centavos is distinct from p_monto_centavos then return jsonb_build_object('ok',false,'error','Orden no coincide.'); end if;
 if exists(select 1 from public.pagos where reserva_id=r.id) or exists(select 1 from public.participantes where reserva_id=r.id)
 or exists(select 1 from public.hila_lugares where reserva_id=r.id) then
  return jsonb_build_object('ok',false,'error','Existe actividad de pago o registro; no liberar.');
 end if;
 if i.estado='liberado' then
  if i.estado_terminal_mp is distinct from p_estado_terminal or r.estado is distinct from estado_final
  then return jsonb_build_object('ok',false,'error','Estado terminal contradictorio.'); end if;
  return jsonb_build_object('ok',true,'reintento',true,'lugares_liberados',0);
 end if;
 if i.estado<>'orden_creada' or r.estado<>'pendiente' then return jsonb_build_object('ok',false,'error','Estado no liberable.'); end if;
 perform 1 from public.salidas where id=any(i.salidas) order by id for update;
 update public.reservas set estado=estado_final where id=r.id;
 update public.hila_checkout_intentos set estado='liberado',estado_terminal_mp=p_estado_terminal,liberado_en=clock_timestamp(),actualizado_en=clock_timestamp() where id=i.id;
 return jsonb_build_object('ok',true,'reintento',false,'lugares_liberados',r.cantidad*cardinality(i.salidas));
end $fn$;

create or replace function public.hila_manager_panel()
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare filas jsonb; metricas jsonb; u uuid;
begin
 u:=public.hila_manager_autorizar();
 if exists(select 1 from public.reservas r where r.estado='pagada' and not public.hila_reserva_liquidada_interno_prod(r.id)) then raise exception 'Hay compras pendientes de conciliacion administrativa'; end if;
 with recientes as (
  select r.*,i.orden_id from public.reservas r join public.hila_checkout_intentos i on i.reserva_id=r.id
  where r.estado in ('pagada','reembolsada','cancelada') and i.estado='confirmado' order by r.pagada_en desc,r.id limit 100
 )
 select coalesce(jsonb_agg(jsonb_build_object(
 'id',r.id,'orden_id',r.orden_id,'nombre_organizador',r.nombre_comprador,'cantidad',r.cantidad,'total_centavos',r.total_centavos,
 'pagada_en',r.pagada_en,'estado',r.estado,
 'saldo_aplicado_centavos',coalesce((select a.importe_centavos from public.hila_saldo_aplicaciones_prod a join public.hila_checkout_intentos j on j.id=a.intento_id where j.reserva_id=r.id and a.estado='consumido'),0),
 'cobro_mp_centavos',coalesce((select p.monto_centavos from public.pagos p where p.reserva_id=r.id and p.orden_proveedor=r.orden_id and p.verificado_en is not null),0),
 'saldo_emitido_centavos',coalesce((select sum(c.importe_centavos) from public.hila_cancelaciones_prod c where c.reserva_id=r.id and c.estado='aplicado' and c.solicitud->>'solucion'='saldo'),0),
 'dinero_devuelto_centavos',coalesce((select sum(c.importe_mp_centavos) from public.hila_cancelaciones_prod c where c.reserva_id=r.id and c.estado='aplicado' and c.solicitud->>'solucion'='reembolso'),0),'cantidad_activa',(select count(*) from public.participantes p where p.reserva_id=r.id and exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo')),
 'reembolso_parcial_centavos',(select coalesce(sum(c.importe_centavos),0) from public.hila_cancelaciones_prod c where c.reserva_id=r.id and c.estado='aplicado'), 'casos_pendientes',(select count(*) from public.hila_cancelaciones_prod c where c.reserva_id=r.id and c.estado in ('preparado','solicitado')),
 'experiencias',(select coalesce(jsonb_agg(jsonb_build_object('salida_id',s.id,'nombre',e.nombre,'fecha',s.fecha_salida,
 'lugares_activos',(select count(*) from public.hila_lugares l where l.reserva_id=r.id and l.salida_id=s.id and l.estado='activo'),'lugares_originales',d.cantidad) order by s.fecha_salida,e.nombre),'[]'::jsonb)
 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id where d.reserva_id=r.id),
 'participantes',(select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'numero',p.numero,'estado',case when not exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo') then 'cancelado' else p.estado end,
 'nombre_completo',case when p.estado='completado' then nullif(btrim(concat_ws(' ',p.nombre,p.apellido)),'') else null end,
 'ficha_disponible',public.hila_manager_ficha_disponible_prod(p.id,u),
 'salidas_canceladas',array(select l.salida_id from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='cancelado' order by l.salida_id)) order by p.numero),'[]'::jsonb)
 from public.participantes p where p.reserva_id=r.id),'correos_enviados',0
 ) order by r.pagada_en desc,r.id),'[]'::jsonb) into filas from recientes r;
 select jsonb_build_object('reservas',count(*) filter(where r.estado='pagada'),'total_centavos',coalesce(sum(r.total_centavos-(select coalesce(sum(c.importe_centavos),0) from public.hila_cancelaciones_prod c where c.reserva_id=r.id and c.estado='aplicado')),0),
 'lugares',coalesce(sum((select count(*) from public.participantes p where p.reserva_id=r.id and exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo'))),0),
 'completados',coalesce(sum((select count(*) from public.participantes p where p.reserva_id=r.id and p.estado='completado' and exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo'))),0),
 'apartados_pendientes',(select count(*) from public.reservas a where a.estado='pendiente')) into metricas
 from public.reservas r where r.estado in ('pagada','cancelada','reembolsada') and exists(select 1 from public.hila_checkout_intentos i where i.reserva_id=r.id and i.estado='confirmado');
 return jsonb_build_object('ok',true,'ambiente','produccion','reservas',filas,'metricas',metricas,'cancelaciones_habilitadas',((select reembolsos_habilitados and politica_cancelacion_prod='comision_real' from public.hila_configuracion where id) and exists(select 1 from public.hila_manager_usuarios where usuario_id=u and activo and reembolsos_autorizados)));
end $fn$;

do $preflight$
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and not ventas_habilitadas and not saldos_habilitados)
 or to_regprocedure('public.hila_reserva_liquidada_interno_prod(uuid)') is null then
  raise exception 'Requiere checkout privado de saldo y ventas/saldo cerrados';
 end if;
end $preflight$;

-- Distribución acumulativa del valor elegible, antes de comisión, en centavos.
-- El descuento comercial ya fue calculado por hila_cancelacion_paso_prod.
-- Acumular antes de redondear evita perder o duplicar centavos entre cancelaciones.
create function public.hila_saldo_dividir_devolucion_interno_prod(
 p_total integer,p_saldo integer,p_elegible_previo integer,p_elegible integer,
 p_comision integer,p_solucion text,p_motivo text,p_vencimiento timestamptz,p_aplicado_en timestamptz
) returns jsonb language plpgsql immutable set search_path='' as $fn$
declare credito integer; efectivo integer; comision integer; convertir integer:=0;
 restituido integer:=0; vencido integer:=0; renovado integer:=0;
begin
 if p_total is null or p_total<=0 or p_saldo is null or p_saldo not between 1 and p_total
 or p_elegible_previo is null or p_elegible_previo<0 or p_elegible is null or p_elegible<0
 or p_elegible_previo::bigint+p_elegible>p_total
 or p_comision is null or p_comision<0
 or p_solucion is null or p_solucion not in ('reembolso','saldo')
 or p_motivo is null or p_motivo not in ('cliente','hila','clima','cambio_hila')
 or (p_solucion='saldo' and p_motivo<>'cliente')
 or (p_comision<>0 and (p_solucion='saldo' or p_motivo<>'cliente'))
 or p_vencimiento is null or p_aplicado_en is null then
  raise exception 'Distribucion de fuentes invalida';
 end if;
 credito:=round((p_elegible_previo::numeric+p_elegible)*p_saldo/p_total)::integer
        -round(p_elegible_previo::numeric*p_saldo/p_total)::integer;
 efectivo:=p_elegible-credito;
 comision:=least(p_comision,efectivo);
 if p_solucion='saldo' then convertir:=efectivo; end if;
 if credito>0 then
  if p_vencimiento>p_aplicado_en then restituido:=credito;
  elsif p_motivo='cliente' then vencido:=credito;
  else renovado:=credito;
  end if;
 end if;
 return jsonb_build_object('elegible_centavos',p_elegible,'credito_original_centavos',credito,
  'efectivo_base_centavos',efectivo,'comision_centavos',comision,
  'reembolso_mp_base_centavos',efectivo-comision-convertir,
  'saldo_restituido_centavos',restituido,'saldo_vencido_centavos',vencido,
  'saldo_renovado_centavos',renovado,'saldo_desde_efectivo_centavos',convertir,
  'saldo_nuevo_centavos',renovado+convertir,'total_comercial_centavos',p_elegible-comision,
  'vigencia_original',p_vencimiento,
  'vigencia_nueva',case when renovado+convertir>0 then ((p_aplicado_en at time zone 'America/Mexico_City')+interval '6 months') at time zone 'America/Mexico_City' end);
end $fn$;

-- Una fila por cancelación aplicada. No cambiar las aplicaciones consumidas:
-- el libro conserva cada compra, cada restitución y cada nueva emisión.
create table public.hila_saldo_restituciones_prod(
 cancelacion_id uuid primary key references public.hila_cancelaciones_prod(id),
 intento_id uuid not null references public.hila_saldo_aplicaciones_prod(intento_id),
 elegible_centavos integer not null check(elegible_centavos>=0),
 credito_original_centavos integer not null check(credito_original_centavos>=0),
 efectivo_base_centavos integer not null check(efectivo_base_centavos>=0),
 comision_centavos integer not null check(comision_centavos>=0),
 reembolso_mp_base_centavos integer not null check(reembolso_mp_base_centavos>=0),
 saldo_restituido_centavos integer not null check(saldo_restituido_centavos>=0),
 saldo_vencido_centavos integer not null check(saldo_vencido_centavos>=0),
 saldo_renovado_centavos integer not null check(saldo_renovado_centavos>=0),
 saldo_desde_efectivo_centavos integer not null check(saldo_desde_efectivo_centavos>=0),
 saldo_nuevo_id uuid unique references public.hila_saldos_prod(id),
 vigencia_original timestamptz not null,
 aplicado_en timestamptz not null,
 check(elegible_centavos::bigint=credito_original_centavos::bigint+efectivo_base_centavos),
 check(credito_original_centavos::bigint=saldo_restituido_centavos::bigint+saldo_vencido_centavos+saldo_renovado_centavos),
 check(efectivo_base_centavos::bigint=comision_centavos::bigint+reembolso_mp_base_centavos+saldo_desde_efectivo_centavos),
 check((saldo_nuevo_id is not null)=(saldo_renovado_centavos::bigint+saldo_desde_efectivo_centavos>0))
);
create index hila_saldo_restituciones_intento on public.hila_saldo_restituciones_prod(intento_id);
alter table public.hila_saldo_restituciones_prod enable row level security;
revoke all on table public.hila_saldo_restituciones_prod from public,anon,authenticated,service_role;

-- Restituir al crédito original no cambia su fecha ni genera otro código.
-- Un crédito original vencido sigue sin ser utilizable; la renovación HILA
-- se emitirá como otro crédito con seis meses, exclusivamente por su importe.
create or replace function public.hila_saldo_importe_disponible_interno_prod(p_saldo_id uuid)
returns bigint language sql stable set search_path='' as $fn$
 select case when s.expira_en>statement_timestamp() then
 s.importe_centavos
 -coalesce((select sum(a.importe_centavos) from public.hila_saldo_aplicaciones_prod a
  where a.saldo_id=s.id and a.estado in ('retenido','consumido')),0)
 +coalesce((select sum(t.saldo_restituido_centavos) from public.hila_saldo_restituciones_prod t
  join public.hila_saldo_aplicaciones_prod a on a.intento_id=t.intento_id where a.saldo_id=s.id and a.estado='consumido'),0)
 else 0 end from public.hila_saldos_prod s where s.id=p_saldo_id;
$fn$;

-- Cotización de fuentes para una reserva pagada con saldo. Sólo el orquestador
-- puede usarla después de validar autorización, política, inventario y comisión.
-- p_elegible = base - ajuste de descuento, sin comisión.
-- No se usa para pagos históricos sin aplicación de saldo.
create function public.hila_saldo_cotizar_fuentes_interno_prod(
 p_reserva_id uuid,p_elegible integer,p_comision integer,p_solucion text,p_motivo text,p_aplicado_en timestamptz
) returns jsonb language plpgsql stable set search_path='' as $fn$
declare r public.reservas%rowtype; a public.hila_saldo_aplicaciones_prod%rowtype; s public.hila_saldos_prod%rowtype;
 previo bigint; casos integer; registrados integer;
begin
 select * into r from public.reservas where id=p_reserva_id and estado='pagada';
 if not found or not public.hila_reserva_liquidada_interno_prod(r.id) then raise exception 'Reserva no liquidada'; end if;
 select ap.* into strict a from public.hila_saldo_aplicaciones_prod ap join public.hila_checkout_intentos i on i.id=ap.intento_id
 where i.reserva_id=r.id and ap.estado='consumido' and i.estado='confirmado';
 select * into strict s from public.hila_saldos_prod where id=a.saldo_id;
 select count(*) into casos from public.hila_cancelaciones_prod where reserva_id=r.id and estado='aplicado';
 select count(*),coalesce(sum(elegible_centavos),0) into registrados,previo from public.hila_saldo_restituciones_prod where intento_id=a.intento_id;
 if casos<>registrados or previo>r.total_centavos then raise exception 'Cancelaciones previas sin desglose'; end if;
 return public.hila_saldo_dividir_devolucion_interno_prod(r.total_centavos,a.importe_centavos,previo::integer,p_elegible,
  p_comision,p_solucion,p_motivo,s.expira_en,p_aplicado_en);
end $fn$;

-- Aplicar al libro DESPUES de verificar la cancelación, en la MISMA transacción
-- que actualiza la reserva y el caso. La integración de casos debe garantizar
-- que la evidencia del proveedor se comprobó directamente, nunca desde el cliente.
-- No expone código en reintentos. No invocar desde el navegador.
create function public.hila_saldo_liquidar_fuentes_interno_prod(p_cancelacion_id uuid)
returns jsonb language plpgsql volatile set search_path='' as $fn$
declare c public.hila_cancelaciones_prod%rowtype; r public.reservas%rowtype; a public.hila_saldo_aplicaciones_prod%rowtype;
 s public.hila_saldos_prod%rowtype; anterior public.hila_saldo_restituciones_prod%rowtype;
 nuevo public.hila_saldos_prod%rowtype; pago public.pagos%rowtype; q jsonb; previo bigint; credito_previo bigint; cash_previo bigint;
 n integer; casos integer; bruto integer; fee integer; cash integer; tokens text; nuevo_importe integer;
begin
 select * into c from public.hila_cancelaciones_prod where id=p_cancelacion_id;
 if not found then raise exception 'Cancelacion inexistente'; end if;
 select * into strict r from public.reservas where id=c.reserva_id for update;
 select * into strict c from public.hila_cancelaciones_prod where id=p_cancelacion_id for update;
 if c.estado<>'aplicado' or c.aplicado_en is null then raise exception 'Cancelacion no aplicada'; end if;
 select * into anterior from public.hila_saldo_restituciones_prod where cancelacion_id=c.id;
 if found then return jsonb_build_object('ok',true,'reintento',true,'saldo_nuevo_id',anterior.saldo_nuevo_id,
  'saldo_restituido_centavos',anterior.saldo_restituido_centavos,'saldo_vencido_centavos',anterior.saldo_vencido_centavos,
  'saldo_renovado_centavos',anterior.saldo_renovado_centavos); end if;
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and saldos_habilitados) then raise exception 'Saldo cerrado'; end if;
 select ap.* into strict a from public.hila_saldo_aplicaciones_prod ap join public.hila_checkout_intentos i on i.id=ap.intento_id
 where i.reserva_id=r.id and i.estado='confirmado' and ap.estado='consumido';
 select * into strict s from public.hila_saldos_prod where id=a.saldo_id for update;
 select count(*) into casos from public.hila_cancelaciones_prod where reserva_id=r.id and estado='aplicado' and id<>c.id;
 select count(*),coalesce(sum(elegible_centavos),0),coalesce(sum(credito_original_centavos),0),coalesce(sum(efectivo_base_centavos),0)
 into n,previo,credito_previo,cash_previo from public.hila_saldo_restituciones_prod where intento_id=a.intento_id;
 if n<>casos or previo>r.total_centavos then raise exception 'Cancelaciones anteriores sin desglose'; end if;
 bruto:=(c.estimacion->>'base_centavos')::integer-(c.estimacion->>'ajuste_descuento_centavos')::integer;
 fee:=(c.estimacion->>'comision_centavos')::integer;
 q:=public.hila_saldo_dividir_devolucion_interno_prod(r.total_centavos,a.importe_centavos,previo::integer,bruto,fee,
 c.solicitud->>'solucion',c.solicitud->>'motivo',s.expira_en,c.aplicado_en);
 cash:=(q->>'reembolso_mp_base_centavos')::integer;
 nuevo_importe:=(q->>'saldo_nuevo_centavos')::integer;
 if c.precio_original_centavos<>r.total_centavos or c.importe_centavos is distinct from (q->>'total_comercial_centavos')::integer
 or fee is distinct from (q->>'comision_centavos')::integer
 or credito_previo+(q->>'credito_original_centavos')::integer>a.importe_centavos
 or cash_previo+(q->>'efectivo_base_centavos')::integer>r.total_centavos-a.importe_centavos
 then raise exception 'Montos por fuente no concilian'; end if;
 if a.importe_centavos=r.total_centavos then
  if exists(select 1 from public.pagos where reserva_id=r.id) then raise exception 'Pago externo inesperado'; end if;
 else
  select * into strict pago from public.pagos where reserva_id=r.id and estado in ('aprobado','reembolsado') and verificado_en is not null;
  if pago.monto_centavos<>r.total_centavos-a.importe_centavos or pago.orden_proveedor is distinct from c.orden_id or pago.referencia_proveedor is distinct from c.pago_id then
   raise exception 'Pago externo no concilia';
  end if;
 end if;
 if cash=0 then
  if c.importe_mp_centavos is distinct from 0 or c.referencia_reembolso is not null then raise exception 'Reembolso externo inesperado'; end if;
 else
  if c.referencia_reembolso is null or c.referencia_reembolso !~ '^REF[A-Z0-9]{1,80}$' or c.referencia_reembolso like 'REFTST%'
   or c.importe_mp_centavos is null or not(c.importe_mp_centavos=cash or
   (cash=pago.monto_centavos and cash_previo=0 and c.importe_mp_centavos=pago.pagado_cliente_centavos))
   then raise exception 'Reembolso externo no concilia'; end if;
 end if;
 if nuevo_importe>0 then
  tokens:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
  insert into public.hila_saldos_prod(cancelacion_id,codigo_hash,importe_centavos,emitido_en,expira_en)
  values(c.id,sha256(convert_to(tokens,'UTF8')),nuevo_importe,c.aplicado_en,(q->>'vigencia_nueva')::timestamptz) returning * into nuevo;
 end if;
 insert into public.hila_saldo_restituciones_prod(cancelacion_id,intento_id,elegible_centavos,credito_original_centavos,efectivo_base_centavos,
  comision_centavos,reembolso_mp_base_centavos,saldo_restituido_centavos,saldo_vencido_centavos,saldo_renovado_centavos,saldo_desde_efectivo_centavos,
  saldo_nuevo_id,vigencia_original,aplicado_en)
 values(c.id,a.intento_id,bruto,(q->>'credito_original_centavos')::integer,(q->>'efectivo_base_centavos')::integer,
  fee,cash,(q->>'saldo_restituido_centavos')::integer,(q->>'saldo_vencido_centavos')::integer,(q->>'saldo_renovado_centavos')::integer,
  (q->>'saldo_desde_efectivo_centavos')::integer,nuevo.id,s.expira_en,c.aplicado_en);
 return q||jsonb_build_object('ok',true,'reintento',false,'saldo_nuevo_id',nuevo.id)
  ||case when tokens is not null then jsonb_build_object('codigo',tokens) else '{}'::jsonb end;
end $fn$;
revoke all on function public.hila_saldo_liquidar_fuentes_interno_prod(uuid) from public,anon,authenticated,service_role;

-- Actualizar el helper de retención para que un saldo restituido se pueda usar.
-- Bajo el mismo bloqueo de saldo; la disponibilidad debe leerse después de
-- adquirirlo. Verificar una coincidencia exacta del código de la migración 015.
do $retencion$
declare original text; nueva text; anterior text:='select s.importe_centavos-coalesce(sum(importe_centavos) filter(where estado in (''retenido'',''consumido'')),0) into disponible from public.hila_saldo_aplicaciones_prod where saldo_id=s.id;';
begin
 select pg_get_functiondef('public.hila_saldo_retener_interno_prod(uuid,text,integer)'::regprocedure) into original;
 nueva:=replace(original,anterior,'disponible:=public.hila_saldo_importe_disponible_interno_prod(s.id);');
 if nueva=original then raise exception 'Version de retencion no coincide'; end if;
 execute nueva;
end $retencion$;

revoke all on function public.hila_saldo_dividir_devolucion_interno_prod(integer,integer,integer,integer,integer,text,text,timestamptz,timestamptz),
 public.hila_saldo_cotizar_fuentes_interno_prod(uuid,integer,integer,text,text,timestamptz),
 public.hila_saldo_importe_disponible_interno_prod(uuid) from public,anon,authenticated,service_role;

create or replace function public.hila_saldo_cotizar_interno_prod(p_salidas uuid[],p_cantidad integer,p_correo text,p_codigo text)
returns jsonb language plpgsql stable set search_path='' as $fn$
declare q jsonb; s public.hila_saldos_prod%rowtype; disponible bigint; total integer; aplicado integer;
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and ventas_habilitadas and saldos_habilitados)
 or p_codigo is null or p_codigo !~ '^[a-f0-9]{64}$'
 or p_correo is null or char_length(p_correo) not between 5 and 254 then
  return jsonb_build_object('ok',false,'error','Saldo no disponible.');
 end if;
 select v.* into s from public.hila_saldos_prod v
 join public.hila_cancelaciones_prod c on c.id=v.cancelacion_id
 join public.reservas r on r.id=c.reserva_id
 where v.codigo_hash=sha256(convert_to(p_codigo,'UTF8')) and lower(btrim(r.correo_comprador))=lower(btrim(p_correo))
 and c.estado='aplicado' and (
  (c.solicitud->>'solucion'='saldo' and c.importe_mp_centavos=0 and c.referencia_reembolso is null
   and not exists(select 1 from public.hila_saldo_restituciones_prod t where t.cancelacion_id=c.id))
  or exists(select 1 from public.hila_saldo_restituciones_prod t where t.cancelacion_id=c.id and t.saldo_nuevo_id=v.id
   and t.saldo_renovado_centavos::bigint+t.saldo_desde_efectivo_centavos=v.importe_centavos)
 )
 and v.expira_en>statement_timestamp();
 if not found then return jsonb_build_object('ok',false,'error','Saldo no disponible.'); end if;
 disponible:=public.hila_saldo_importe_disponible_interno_prod(s.id);
 if disponible is null or disponible<=0 then return jsonb_build_object('ok',false,'error','Saldo no disponible.'); end if;
 q:=public.hila_cotizar_dinamico(p_salidas,p_cantidad);
 if q->>'ok' is distinct from 'true' then return q; end if;
 total:=(q->>'total_centavos')::integer;
 aplicado:=least(total,disponible)::integer;
 return q||jsonb_build_object('saldo_disponible_centavos',disponible,'saldo_aplicado_centavos',aplicado,
 'importe_mp_centavos',total-aplicado,'saldo_restante_centavos',disponible-aplicado,'saldo_expira_en',s.expira_en);
end $fn$;
revoke all on function public.hila_saldo_cotizar_interno_prod(uuid[],integer,text,text) from public,anon,authenticated,service_role;

-- Regresión pura, sin datos personales, sin pagos externos.
do $pruebas$
declare x jsonb; v timestamptz:='2027-07-01 12:00:00-06'; antes timestamptz:='2027-06-20 12:00:00-06'; despues timestamptz:='2027-07-02 12:00:00-06';
begin
 x:=public.hila_saldo_dividir_devolucion_interno_prod(580000,180000,0,290000,10000,'reembolso','cliente',v,antes);
 if x->>'saldo_restituido_centavos'<>'90000' or x->>'reembolso_mp_base_centavos'<>'190000' or x->>'saldo_nuevo_centavos'<>'0' then raise exception 'Mixto parcial'; end if;
 x:=public.hila_saldo_dividir_devolucion_interno_prod(580000,180000,290000,290000,0,'reembolso','hila',v,despues);
 if x->>'saldo_renovado_centavos'<>'90000' or x->>'reembolso_mp_base_centavos'<>'200000' or (x->>'vigencia_nueva')::timestamptz<>'2028-01-02 12:00:00-06'::timestamptz then raise exception 'Renovacion HILA'; end if;
 x:=public.hila_saldo_dividir_devolucion_interno_prod(580000,180000,0,580000,0,'saldo','cliente',v,despues);
 if x->>'saldo_vencido_centavos'<>'180000' or x->>'saldo_desde_efectivo_centavos'<>'400000' or x->>'reembolso_mp_base_centavos'<>'0' then raise exception 'Vigencia original'; end if;
 x:=public.hila_saldo_dividir_devolucion_interno_prod(400000,400000,0,400000,1000,'reembolso','cliente',v,antes);
 if x->>'saldo_restituido_centavos'<>'400000' or x->>'comision_centavos'<>'0' or x->>'reembolso_mp_base_centavos'<>'0' then raise exception 'Saldo total no se convierte en efectivo'; end if;
 x:=public.hila_saldo_dividir_devolucion_interno_prod(400000,400000,0,0,1000,'reembolso','cliente',v,antes);
 if x->>'total_comercial_centavos'<>'0' or x->>'saldo_nuevo_centavos'<>'0' then raise exception 'Sin devolucion'; end if;
end $pruebas$;

create or replace function public.hila_consultar_intento_prod(p_intento_id uuid,p_orden_id text)
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare i public.hila_checkout_intentos%rowtype; r public.reservas%rowtype; a public.hila_saldo_aplicaciones_prod%rowtype;
begin
 if (p_intento_id is null)=(p_orden_id is null) then return jsonb_build_object('ok',false,'error','Identificador invalido.'); end if;
 select * into i from public.hila_checkout_intentos
 where (p_intento_id is not null and id=p_intento_id) or (p_orden_id is not null and orden_id=p_orden_id);
 if not found then return jsonb_build_object('ok',false,'error','Intento inexistente.'); end if;
 select * into strict r from public.reservas where id=i.reserva_id;
 select * into a from public.hila_saldo_aplicaciones_prod where intento_id=i.id;
 return jsonb_build_object('ok',true,'ambiente','produccion','intento_id',i.id,'reserva_id',r.id,
  'orden_id',i.orden_id,'referencia_externa',i.referencia_externa,'estado',i.estado,'estado_reserva',r.estado,
  'total_centavos',r.total_centavos,'saldo_aplicado_centavos',coalesce(a.importe_centavos,0),'importe_mp_centavos',r.total_centavos-coalesce(a.importe_centavos,0),'cantidad',r.cantidad,'moneda',r.moneda,'salidas',to_jsonb(i.salidas),
  'correo_comprador',r.correo_comprador,'nombre_comprador',r.nombre_comprador);
end $fn$;
create or replace function public.hila_estado_checkout_prod()
returns jsonb language sql stable security definer set search_path='' as $fn$
 select jsonb_build_object('ok',true,'ambiente','produccion',
  'ventas_habilitadas',coalesce((select ventas_habilitadas and registro_habilitado and correos_habilitados from public.hila_configuracion where id and ambiente='produccion'),false),
  'saldos_habilitados',coalesce((select ventas_habilitadas and registro_habilitado and correos_habilitados and saldos_habilitados from public.hila_configuracion where id and ambiente='produccion'),false));
$fn$;

-- Envoltorios con permisos explícitos y search_path fijo. Los helpers
-- originales no se exponen; la emisión sigue desactivada.
create function public.hila_saldo_cotizar_prod(p_salidas uuid[],p_cantidad integer,p_correo text,p_codigo text)
returns jsonb language sql stable security definer set search_path='' as $fn$
 select public.hila_saldo_cotizar_interno_prod(p_salidas,p_cantidad,p_correo,p_codigo);
$fn$;
create function public.hila_saldo_preparar_checkout_prod(p_intento_id uuid,p_salidas uuid[],p_cantidad integer,p_nombre text,p_correo text,p_total_esperado integer,p_codigo text,p_saldo_esperado integer)
returns jsonb language sql volatile security definer set search_path='' as $fn$
 select public.hila_saldo_preparar_checkout_interno_prod(p_intento_id,p_salidas,p_cantidad,p_nombre,p_correo,p_total_esperado,p_codigo,p_saldo_esperado);
$fn$;
create function public.hila_saldo_confirmar_total_prod(p_intento_id uuid)
returns jsonb language sql volatile security definer set search_path='' as $fn$
 select public.hila_saldo_confirmar_total_interno_prod(p_intento_id);
$fn$;
create function public.hila_saldo_asociar_orden_prod(p_intento_id uuid,p_orden_id text,p_referencia text,p_monto_centavos integer)
returns jsonb language sql volatile security definer set search_path='' as $fn$
 select public.hila_saldo_asociar_orden_interno_prod(p_intento_id,p_orden_id,p_referencia,p_monto_centavos);
$fn$;
create function public.hila_saldo_confirmar_pago_prod(p_intento_id uuid,p_orden_id text,p_pago_id text,p_referencia text,p_importe_centavos integer,p_pagado_cliente_centavos bigint,p_mensualidades integer,p_tarjeta_credito boolean)
returns jsonb language sql volatile security definer set search_path='' as $fn$
 select public.hila_saldo_confirmar_pago_interno_prod(p_intento_id,p_orden_id,p_pago_id,p_referencia,p_importe_centavos,p_pagado_cliente_centavos,p_mensualidades,p_tarjeta_credito);
$fn$;
create function public.hila_saldo_liberar_checkout_prod(p_intento_id uuid,p_orden_id text,p_referencia text,p_monto_centavos integer,p_estado_terminal text)
returns jsonb language sql volatile security definer set search_path='' as $fn$
 select public.hila_saldo_liberar_checkout_interno_prod(p_intento_id,p_orden_id,p_referencia,p_monto_centavos,p_estado_terminal);
$fn$;

do $permisos$
declare fn text; rol text;
begin
 foreach fn in array array[
 'public.hila_saldo_cotizar_prod(uuid[],integer,text,text)',
 'public.hila_saldo_preparar_checkout_prod(uuid,uuid[],integer,text,text,integer,text,integer)',
 'public.hila_saldo_confirmar_total_prod(uuid)',
 'public.hila_saldo_asociar_orden_prod(uuid,text,text,integer)',
 'public.hila_saldo_confirmar_pago_prod(uuid,text,text,text,integer,bigint,integer,boolean)',
 'public.hila_saldo_liberar_checkout_prod(uuid,text,text,integer,text)'] loop
 execute format('revoke all on function %s from public,anon,authenticated,service_role',fn);

 foreach rol in array array['anon','authenticated','service_role'] loop
  if has_function_privilege(rol,fn,'EXECUTE') then raise exception 'RPC expuesto'; end if;
 end loop;
 end loop;
end $permisos$;

do $regresion$
declare fecha date; v uuid; w uuid; i uuid; j uuid; k uuid; l uuid; m uuid; rid uuid; rid2 uuid; rid3 uuid; cid uuid:=gen_random_uuid(); sid uuid; u uuid; x jsonb; q jsonb; tok text; ref text; o text; pay text; marca text; hoy date:=(now() at time zone 'America/Mexico_City')::date;
begin
 if exists(select 1 from public.hila_configuracion where saldos_habilitados) then raise exception 'Saldo no debe estar activo'; end if;
 if has_function_privilege('authenticated','public.hila_saldo_emision_aplicar_interno_prod(uuid)','EXECUTE') or has_function_privilege('service_role','public.hila_saldo_emision_aplicar_interno_prod(uuid)','EXECUTE') or has_function_privilege('anon','public.hila_saldo_emision_preparar_interno_prod(uuid,uuid[],integer[],text,date,uuid,integer,date,integer,text,text)','EXECUTE') then raise exception 'Permisos de emision expuestos'; end if;
 begin
  select usuario_id into u from public.hila_manager_usuarios where activo and reembolsos_autorizados order by usuario_id limit 1;
  if u is null then raise exception 'Falta operador de cancelacion para regresion'; end if;
  perform set_config('request.jwt.claim.sub',u::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
  select d::date into fecha from generate_series((hoy+365)::timestamp,(hoy+730)::timestamp,interval '1 day') d
   where not exists(select 1 from public.salidas s where s.experiencia_id='vf' and s.fecha_salida in (d::date,d::date+1)) order by d limit 1;
  if fecha is null then raise exception 'Sin fecha libre para regresion'; end if;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,capacidad,precio_centavos,estado_publicacion,venta_habilitada)
  values('vf',fecha,fecha,4,580000,'abierta',true) returning id into v;
  update public.hila_configuracion set ventas_habilitadas=true,saldos_habilitados=true,registro_habilitado=true,registro_version='REGRESION-SALDO',politica_cancelacion_prod='comision_real',reembolsos_habilitados=true where id;
  i:=gen_random_uuid();j:=gen_random_uuid();k:=gen_random_uuid();l:=gen_random_uuid();m:=gen_random_uuid();
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,capacidad,precio_centavos,estado_publicacion,venta_habilitada) values('vf',fecha+1,fecha+1,4,400000,'abierta',true) returning id into w;
  x:=public.hila_preparar_checkout_prod(i,array[v],1,'Regresion saldo','saldo@example.invalid',580000);
  if x->>'ok' is distinct from 'true' then raise exception 'No se preparo compra original'; end if;
  rid:=(x->>'reserva_id')::uuid;ref:=x->>'referencia_externa';o:='ORDREG'||upper(replace(i::text,'-',''));pay:='PAYREG'||upper(replace(i::text,'-',''));
  x:=public.hila_asociar_orden_prod(i,o,ref,580000);if x->>'ok' is distinct from 'true' then raise exception 'No se asocio compra original'; end if;
  x:=public.hila_confirmar_pago_prod(i,o,pay,ref,580000,580000,1,true);if x->>'ok' is distinct from 'true' then raise exception 'No se confirmo compra original'; end if;
  q:=public.hila_cancelacion_cotizar_interno_prod(rid,array[v],array[1],'cliente',hoy,null,null,'saldo');
  if q->>'ok' is distinct from 'true' or (q->>'total_estimado_centavos')::integer<>580000 then raise exception 'Cotizacion saldo incorrecta: %',q; end if;
  x:=public.hila_saldo_emision_preparar_interno_prod(rid,array[v],array[1],'cliente',hoy,cid,580000,hoy,null,null,'saldo');
  if x->>'estado' is distinct from 'preparado' then raise exception 'Preparacion saldo incorrecta'; end if;
  -- Simula reclamacion interna y verificacion previa sin llamar al proveedor.
  x:=public.hila_manager_cancelacion_caso_prod(cid,'iniciar');
  x:=public.hila_cancelacion_datos_prod(cid,true);if x->>'estado' is distinct from 'solicitado' then raise exception 'No se reclamo saldo'; end if;
  x:=public.hila_saldo_emision_aplicar_interno_prod(cid);sid:=(x->>'saldo_id')::uuid;tok:=x->>'codigo';
  if x->>'ok' is distinct from 'true' or tok is null or (x->>'importe_centavos')::integer<>580000 or public.hila_ocupacion(v)<>0
   or (select estado from public.pagos where reserva_id=rid)<>'aprobado' then raise exception 'Emision o liberacion incorrecta'; end if;

  -- Compra original 5800. Primer canje 4000 cubierto integramente con saldo.
  q:=public.hila_saldo_cotizar_interno_prod(array[w],1,'otro@example.invalid',tok);
  if q->>'ok' is distinct from 'false' then raise exception 'Cotizacion revela saldo a otro titular'; end if;
  q:=public.hila_saldo_cotizar_interno_prod(array[w],1,'SALDO@example.invalid',tok);
  if q->>'saldo_aplicado_centavos' is distinct from '400000' or q->>'importe_mp_centavos' is distinct from '0' or q->>'saldo_restante_centavos' is distinct from '180000' then raise exception 'Cotizacion total incorrecta'; end if;
  x:=public.hila_saldo_preparar_checkout_interno_prod(j,array[w],1,'Regresion saldo','saldo@example.invalid',400000,tok,399999);
  if x->>'ok' is distinct from 'false' or exists(select 1 from public.hila_checkout_intentos where id=j) then raise exception 'Cotizacion obsoleta dejo apartado'; end if;
  x:=public.hila_saldo_preparar_checkout_interno_prod(j,array[w],1,'Regresion saldo','saldo@example.invalid',400000,tok,400000);
  if x->>'ok' is distinct from 'true' then raise exception 'Preparacion total fallo'; end if;
  rid2:=(x->>'reserva_id')::uuid;
  if public.hila_reserva_liquidada_interno_prod(rid2) then raise exception 'Retencion considerada pago'; end if;
  x:=public.hila_asociar_orden_prod(j,'ORDREG'||upper(replace(j::text,'-','')),x->>'referencia_externa',400000);
  if x->>'ok' is distinct from 'false' then raise exception 'Ruta MP heredada acepta saldo'; end if;
  x:=public.hila_saldo_confirmar_total_interno_prod(j);
  if x->>'ok' is distinct from 'true' or not public.hila_reserva_liquidada_interno_prod(rid2)
   or not public.hila_registro_reserva_elegible(rid2) or not public.hila_correo_reserva_elegible_prod(rid2)
   or exists(select 1 from public.pagos where reserva_id=rid2)
   or (select count(*) from public.hila_correos_prod where reserva_id=rid2 and tipo='compra_confirmada')<>1
   or public.hila_saldo_importe_disponible_interno_prod(sid)<>180000 then raise exception 'Liquidacion total incorrecta'; end if;
  x:=public.hila_saldo_confirmar_total_interno_prod(j);
  if x->>'reintento' is distinct from 'true' or public.hila_saldo_importe_disponible_interno_prod(sid)<>180000 then raise exception 'Doble consumo'; end if;

  -- Segunda compra 5800: remanente 1800, diferencia 4000.
  q:=public.hila_saldo_cotizar_interno_prod(array[v],1,'saldo@example.invalid',tok);
  if q->>'saldo_aplicado_centavos' is distinct from '180000' or q->>'importe_mp_centavos' is distinct from '400000' then raise exception 'Cotizacion mixta incorrecta'; end if;
  x:=public.hila_saldo_preparar_checkout_interno_prod(k,array[v],1,'Regresion saldo','saldo@example.invalid',580000,tok,180000);
  if x->>'ok' is distinct from 'true' then raise exception 'Preparacion mixta fallo'; end if;
  rid3:=(x->>'reserva_id')::uuid;ref:=x->>'referencia_externa';o:='ORDREG'||upper(replace(k::text,'-',''));
  x:=public.hila_saldo_asociar_orden_interno_prod(k,o,ref,580000);
  if x->>'ok' is distinct from 'false' then raise exception 'Asociacion por importe completo aceptada'; end if;
  x:=public.hila_saldo_asociar_orden_interno_prod(k,o,ref,400000);
  if x->>'ok' is distinct from 'true' then raise exception 'Asociacion mixta fallo'; end if;
  x:=public.hila_liberar_checkout_prod(k,o,ref,580000,'expired');
  if x->>'ok' is distinct from 'false' then raise exception 'Ruta heredada libero saldo'; end if;
  x:=public.hila_saldo_liberar_checkout_interno_prod(k,o,ref,400000,'expired');
  if x->>'ok' is distinct from 'true' or public.hila_saldo_importe_disponible_interno_prod(sid)<>180000 then raise exception 'Liberacion mixta incorrecta'; end if;

  -- Reintento con nueva orden; saldo se consume una sola vez tras ingreso de 4000.
  x:=public.hila_saldo_preparar_checkout_interno_prod(l,array[v],1,'Regresion saldo','saldo@example.invalid',580000,tok,180000);
  if x->>'ok' is distinct from 'true' then raise exception 'Preparacion posterior a expiracion fallo'; end if;
  ref:=x->>'referencia_externa';o:='ORDREG'||upper(replace(l::text,'-',''));pay:='PAYREG'||upper(replace(l::text,'-',''));
  if public.hila_saldo_asociar_orden_interno_prod(l,o,ref,400000)->>'ok' is distinct from 'true' then raise exception 'Asociacion fallo'; end if;
  x:=public.hila_confirmar_pago_prod(l,o,pay,ref,580000,600000,24,true);
  if x->>'ok' is distinct from 'false' then raise exception 'Ruta heredada confirma saldo'; end if;
  x:=public.hila_saldo_confirmar_pago_interno_prod(l,o,pay,ref,400000,430000,24,true);
  if x->>'ok' is distinct from 'true' then raise exception 'Confirmacion mixta fallo'; end if;
  m:=(x->>'reserva_id')::uuid;
  if not public.hila_reserva_liquidada_interno_prod(m) or not public.hila_registro_reserva_elegible(m)
   or (select count(*) from public.pagos where reserva_id=m and monto_centavos=400000 and pagado_cliente_centavos=430000 and mensualidades=24)<>1
   or (select count(*) from public.hila_correos_prod where reserva_id=m and tipo='compra_confirmada')<>1
   or public.hila_saldo_importe_disponible_interno_prod(sid)<>0 then raise exception 'Liquidacion mixta incorrecta'; end if;
  x:=public.hila_saldo_confirmar_pago_interno_prod(l,o,pay,ref,400000,430000,24,true);
  if x->>'reintento' is distinct from 'true' then raise exception 'Confirmacion duplicada'; end if;
  raise exception using errcode='PZ019',message='ROLLBACK_REGRESION_SALDO_CHECKOUT';
 exception when sqlstate 'PZ019' then
  get stacked diagnostics marca=message_text;
  if marca<>'ROLLBACK_REGRESION_SALDO_CHECKOUT' then raise; end if;
 end;
 if exists(select 1 from public.hila_configuracion where ventas_habilitadas or saldos_habilitados)
 or exists(select 1 from public.hila_saldos_prod where id=sid)
 or exists(select 1 from public.reservas where id in (rid,rid2,rid3,m))
 or exists(select 1 from public.salidas where id in(v,w)) then raise exception 'Prueba no revertida'; end if;
end $regresion$;

do $verificacion$
declare previo record; fn text; rol text;
begin
 select * into strict previo from pg_temp.hila019_preflight;
 if (select to_jsonb(c) from public.hila_configuracion c where id) is distinct from previo.configuracion
 or (select count(*) from public.reservas)<>previo.reservas
 or (select count(*) from public.pagos)<>previo.pagos
 or (select count(*) from public.hila_cancelaciones_prod)<>previo.cancelaciones
 or (select count(*) from public.hila_correos_prod)<>previo.correos
 or (select count(*) from public.participantes)<>previo.participantes
 or (select count(*) from public.hila_lugares)<>previo.lugares
 or exists(select 1 from public.hila_saldos_prod)
 or exists(select 1 from public.hila_saldo_aplicaciones_prod)
 or exists(select 1 from public.hila_saldo_restituciones_prod)
 or exists(select 1 from pg_temp.hila019_elegibilidad x where x.registro is distinct from public.hila_registro_reserva_elegible(x.id)
 or x.correo is distinct from public.hila_correo_reserva_elegible_prod(x.id))
 then raise exception 'La regresion altero datos existentes o su elegibilidad'; end if;
 foreach rol in array array['anon','authenticated','service_role'] loop
  if has_table_privilege(rol,'public.hila_saldo_restituciones_prod','SELECT,INSERT,UPDATE,DELETE') then raise exception 'Libro expuesto'; end if;
  foreach fn in array array[
  'public.hila_saldo_cotizar_prod(uuid[],integer,text,text)',
  'public.hila_saldo_preparar_checkout_prod(uuid,uuid[],integer,text,text,integer,text,integer)',
  'public.hila_saldo_confirmar_total_prod(uuid)',
  'public.hila_saldo_asociar_orden_prod(uuid,text,text,integer)',
  'public.hila_saldo_confirmar_pago_prod(uuid,text,text,text,integer,bigint,integer,boolean)',
  'public.hila_saldo_liberar_checkout_prod(uuid,text,text,integer,text)',
  'public.hila_saldo_liquidar_fuentes_interno_prod(uuid)'] loop
   if has_function_privilege(rol,fn,'EXECUTE') then raise exception 'RPC de saldo expuesto'; end if;
  end loop;
 end loop;
 if not has_function_privilege('service_role','public.hila_confirmar_pago_prod(uuid,text,text,text,integer,bigint,integer,boolean)','EXECUTE')
 or not has_function_privilege('service_role','public.hila_comision_reporte_prod(uuid,text,uuid,text,integer)','EXECUTE')
 or not has_function_privilege('authenticated','public.hila_manager_panel()','EXECUTE') then raise exception 'Permisos existentes alterados'; end if;
end $verificacion$;
commit;
select 'HILA PROD: checkout de saldo y pruebas internas verificados (sin activar)' as resultado,
 (select ventas_habilitadas from public.hila_configuracion where id) as ventas_habilitadas,
 (select saldos_habilitados from public.hila_configuracion where id) as saldos_habilitados,
 (select count(*) from public.hila_saldos_prod) as saldos_emitidos,
 (select count(*) from public.hila_saldo_aplicaciones_prod) as aplicaciones;
