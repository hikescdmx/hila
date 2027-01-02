-- BORRADOR DE INTEGRACION DE SALDO: NO EJECUTAR.
-- Sin permisos externos; requiere integración de checkout, registro, correos,
-- Manager y cancelaciones mixtas antes de promover a migration.
-- Las funciones separadas mantienen intacta la ruta normal de Mercado Pago.
begin;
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
commit;

