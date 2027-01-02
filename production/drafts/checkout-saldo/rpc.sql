-- BORRADOR: NO EJECUTAR sin la integración y regresión completa.
-- Instalar con ventas/saldo cerrados; las funciones privadas siguen sin
-- permisos para anon/authenticated. Sólo Edge puede consultar o usar códigos.
begin;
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
 execute format('grant execute on function %s to service_role',fn);
 foreach rol in array array['anon','authenticated'] loop
  if has_function_privilege(rol,fn,'EXECUTE') then raise exception 'RPC expuesto'; end if;
 end loop;
 end loop;
end $permisos$;
commit;
