-- HILA PROD 016 | Compatibilidad de financiación hasta 24 mensualidades.
-- No modifica precios, ventas, reservas reales, correos ni comisiones.
-- Desplegar las 3 Edge Functions correspondientes antes de reabrir el checkout.
begin;
do $preflight$
declare def text; nueva text;
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and not ventas_habilitadas)
 or to_regclass('public.hila_saldos_prod') is null then raise exception 'Requiere HILA PROD 015 y ventas cerradas'; end if;
 select pg_get_functiondef('public.hila_confirmar_pago_prod(uuid,text,text,text,integer,bigint,integer,boolean)'::regprocedure) into def;
 nueva:=replace(def,'p_mensualidades between 2 and 12','p_mensualidades between 2 and 24');
 if def=nueva then raise exception 'Firma o version de conciliacion inesperada; no se modifico nada'; end if;
 execute nueva;
end $preflight$;
alter table public.pagos drop constraint hila_pago_prod_aprobado;
alter table public.pagos add constraint hila_pago_prod_aprobado check(estado<>'aprobado' or
 (orden_proveedor is not null and pagado_cliente_centavos is not null and tarjeta_credito is not null
 and (pagado_cliente_centavos=monto_centavos or
 (tarjeta_credito is true and mensualidades is not null and mensualidades between 2 and 24))));
do $regresion$
declare fn text:='public.hila_confirmar_pago_prod(uuid,text,text,text,integer,bigint,integer,boolean)'; fecha date; v uuid; i uuid; r uuid; ref text; o text; pay text; x jsonb; m integer; marca text;
begin
 if has_function_privilege('anon',fn,'EXECUTE') or has_function_privilege('authenticated',fn,'EXECUTE') or not has_function_privilege('service_role',fn,'EXECUTE') then raise exception 'Permisos de conciliacion alterados'; end if;
 begin
  select d::date into fecha from generate_series(((clock_timestamp() at time zone 'America/Mexico_City')::date+365)::timestamp,((clock_timestamp() at time zone 'America/Mexico_City')::date+730)::timestamp,interval '1 day') d
  where not exists(select 1 from public.salidas s where s.experiencia_id='vf' and s.fecha_salida=d::date) order by d limit 1;
  if fecha is null then raise exception 'Sin fecha libre para prueba'; end if;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,capacidad,precio_centavos,estado_publicacion,venta_habilitada)
  values('vf',fecha,fecha,6,580000,'abierta',true) returning id into v;
  update public.hila_configuracion set ventas_habilitadas=true where id;
  foreach m in array array[18,24] loop
   i:=gen_random_uuid(); o:='ORDREG'||upper(replace(i::text,'-','')); pay:='PAYREG'||upper(replace(i::text,'-',''));
   x:=public.hila_preparar_checkout_prod(i,array[v],1,'Regresion interna','test@example.invalid',580000);
   if x->>'ok' is distinct from 'true' then raise exception 'Preparacion fallo: %',x; end if;
   r:=(x->>'reserva_id')::uuid; ref:=x->>'referencia_externa';
   x:=public.hila_asociar_orden_prod(i,o,ref,580000);
   if x->>'ok' is distinct from 'true' then raise exception 'Asociacion fallo'; end if;
   x:=public.hila_confirmar_pago_prod(i,o,pay,ref,580000,640000,25,true);
   if x->>'ok' is distinct from 'false' then raise exception 'Importe financiado a 25 aceptado'; end if;
   x:=public.hila_confirmar_pago_prod(i,o,pay,ref,580000,640000,m,true);
   if x->>'ok' is distinct from 'true' or (select count(*) from public.pagos where reserva_id=r and mensualidades=m and monto_centavos=580000 and pagado_cliente_centavos=640000)<>1 then raise exception 'Conciliacion % meses fallo: %',m,x; end if;
   x:=public.hila_confirmar_pago_prod(i,o,pay,ref,580000,640000,m,true);
   if x->>'reintento' is distinct from 'true' then raise exception 'Reintento no idempotente'; end if;
  end loop;
  raise exception using errcode='PZ016',message='ROLLBACK_REGRESION_016';
 exception when sqlstate 'PZ016' then
  get stacked diagnostics marca=message_text;
  if marca<>'ROLLBACK_REGRESION_016' then raise; end if;
 end;
 if exists(select 1 from public.salidas where id=v) or exists(select 1 from public.hila_configuracion where ventas_habilitadas) or exists(select 1 from public.hila_checkout_intentos where id=i) then raise exception 'No se revirtio la prueba'; end if;
end $regresion$;
commit;
select 'HILA PROD: financiacion hasta 24 mensualidades; regresion local OK' as resultado,
 (select ventas_habilitadas from public.hila_configuracion where id) as ventas_habilitadas;
