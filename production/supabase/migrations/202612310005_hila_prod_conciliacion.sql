-- HILA PROD 005: asociación de orden y confirmación atómica de pago.
-- Solo instala RPC privados; no se conecta a Mercado Pago ni habilita ventas.
begin;

do $preflight$
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and not ventas_habilitadas)
 or exists(select 1 from public.reservas) or exists(select 1 from public.pagos)
 or exists(select 1 from public.participantes) or exists(select 1 from public.hila_lugares)
 or to_regclass('public.hila_checkout_intentos') is null
 then raise exception 'Instalar 005 en Hila-prod despues de 004, sin reservas y con ventas cerradas'; end if;
end $preflight$;

-- Separar precio HILA de lo que paga un cliente con financiación.
-- No representa el importe líquido depositado al comercio.
alter table public.pagos
 add column orden_proveedor text unique,
 add column pagado_cliente_centavos bigint check(pagado_cliente_centavos is null or pagado_cliente_centavos>=monto_centavos),
 add column mensualidades integer check(mensualidades is null or mensualidades between 1 and 120),
 add column tarjeta_credito boolean,
 add constraint hila_pago_prod_aprobado check(estado<>'aprobado' or
  (orden_proveedor is not null and pagado_cliente_centavos is not null and tarjeta_credito is not null
  and (pagado_cliente_centavos=monto_centavos or
    (tarjeta_credito is true and mensualidades is not null and mensualidades between 2 and 12))));

-- Sólo se invoca desde un servidor de confianza, después de contrastar la
-- respuesta de Mercado Pago con la intención local. No aceptar IDs QA.
create function public.hila_asociar_orden_prod(p_intento_id uuid,p_orden_id text,p_referencia text,p_monto_centavos integer)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare i public.hila_checkout_intentos%rowtype; r public.reservas%rowtype;
begin
 if p_orden_id is null or p_orden_id !~ '^ORD[A-Z0-9]{1,64}$' or p_orden_id like 'ORDTST%' then
  return jsonb_build_object('ok',false,'error','Orden no valida para produccion.');
 end if;
 select * into i from public.hila_checkout_intentos where id=p_intento_id for update;
 if not found then return jsonb_build_object('ok',false,'error','Intento inexistente.'); end if;
 select * into strict r from public.reservas where id=i.reserva_id for update;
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

-- Lectura privada: sirve para reintentar la creación y reconciliar webhooks.
-- La búsqueda debe poder hacerse por orden O por intento; nunca expuesta al público.
create function public.hila_consultar_intento_prod(p_intento_id uuid,p_orden_id text)
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare i public.hila_checkout_intentos%rowtype; r public.reservas%rowtype;
begin
 if (p_intento_id is null)=(p_orden_id is null) then return jsonb_build_object('ok',false,'error','Identificador invalido.'); end if;
 select * into i from public.hila_checkout_intentos
 where (p_intento_id is not null and id=p_intento_id) or (p_orden_id is not null and orden_id=p_orden_id);
 if not found then return jsonb_build_object('ok',false,'error','Intento inexistente.'); end if;
 select * into strict r from public.reservas where id=i.reserva_id;
 return jsonb_build_object('ok',true,'ambiente','produccion','intento_id',i.id,'reserva_id',r.id,
  'orden_id',i.orden_id,'referencia_externa',i.referencia_externa,'estado',i.estado,'estado_reserva',r.estado,
  'total_centavos',r.total_centavos,'cantidad',r.cantidad,'moneda',r.moneda,'salidas',to_jsonb(i.salidas),
  'correo_comprador',r.correo_comprador,'nombre_comprador',r.nombre_comprador);
end $fn$;

-- El servidor comprobará orden, transacciones, moneda, referencia,
-- importes, contracargos y devoluciones consultando directamente al proveedor.
-- El RPC es el segundo control: cantidades y estados coherentes, más
-- una sola confirmación atómica con participantes y lugares individuales.
-- No depende de que las ventas sigan abiertas: un cobro anterior se concilia
-- incluso si se suspendieron nuevas compras.
create function public.hila_confirmar_pago_prod(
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
  not (p_tarjeta_credito is true and p_mensualidades is not null and p_mensualidades between 2 and 12))
 then return jsonb_build_object('ok',false,'error','Datos de conciliacion incompatibles.'); end if;
 select * into i from public.hila_checkout_intentos where id=p_intento_id for update;
 if not found then return jsonb_build_object('ok',false,'error','Intento inexistente.'); end if;
 select * into strict r from public.reservas where id=i.reserva_id for update;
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

revoke all on function public.hila_asociar_orden_prod(uuid,text,text,integer),public.hila_consultar_intento_prod(uuid,text),
 public.hila_confirmar_pago_prod(uuid,text,text,text,integer,bigint,integer,boolean) from public,anon,authenticated,service_role;
grant execute on function public.hila_asociar_orden_prod(uuid,text,text,integer),public.hila_consultar_intento_prod(uuid,text),
 public.hila_confirmar_pago_prod(uuid,text,text,text,integer,bigint,integer,boolean) to service_role;

-- Prueba íntegramente local y reversible. IDs sintéticos nunca salen a la API.
do $regresion$
declare fn text; v uuid; c uuid; fecha date; i uuid:=gen_random_uuid(); r uuid; ref text; o text; pay text; x jsonb; marca text;
begin
 foreach fn in array array['public.hila_asociar_orden_prod(uuid,text,text,integer)','public.hila_consultar_intento_prod(uuid,text)','public.hila_confirmar_pago_prod(uuid,text,text,text,integer,bigint,integer,boolean)'] loop
  if has_function_privilege('anon',fn,'EXECUTE') or has_function_privilege('authenticated',fn,'EXECUTE')
  or not has_function_privilege('service_role',fn,'EXECUTE') then raise exception 'Permisos incorrectos: %',fn; end if;
 end loop;
 begin
  select d::date into fecha from generate_series(
   ((clock_timestamp() at time zone 'America/Mexico_City')::date+365)::timestamp,
   ((clock_timestamp() at time zone 'America/Mexico_City')::date+730)::timestamp,interval '1 day') d
   where not exists(select 1 from public.salidas s where s.experiencia_id in ('vf','col') and s.fecha_salida=d::date) order by d limit 1;
  if fecha is null then raise exception 'No hay fecha libre para regresion'; end if;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,capacidad,precio_centavos,estado_publicacion,venta_habilitada)
   values('vf',fecha,fecha,3,580000,'abierta',true) returning id into v;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,capacidad,precio_centavos,estado_publicacion,venta_habilitada)
   values('col',fecha,fecha,3,510000,'abierta',true) returning id into c;
  update public.hila_configuracion set ventas_habilitadas=true where id;
  x:=public.hila_preparar_checkout_prod(i,array[v,c],2,'Prueba Interna','test@example.invalid',2071000);
  if x->>'ok' is distinct from 'true' then raise exception 'No se preparó reserva: %',x; end if;
  r:=(x->>'reserva_id')::uuid; ref:=x->>'referencia_externa'; o:='ORDREG'||upper(replace(i::text,'-','')); pay:='PAYREG'||upper(replace(i::text,'-',''));
  update public.hila_configuracion set ventas_habilitadas=false where id;
  x:=public.hila_asociar_orden_prod(i,'ORDTST123',ref,2071000);
  if x->>'ok' is distinct from 'false' then raise exception 'Orden QA aceptada'; end if;
  x:=public.hila_asociar_orden_prod(i,o,ref,1);
  if x->>'ok' is distinct from 'false' then raise exception 'Importe incorrecto aceptado'; end if;
  x:=public.hila_asociar_orden_prod(i,o,ref,2071000);
  if x->>'ok' is distinct from 'true' then raise exception 'No se asoció orden'; end if;
  x:=public.hila_asociar_orden_prod(i,o,ref,2071000);
  if x->>'reintento' is distinct from 'true' then raise exception 'Asociación duplicada'; end if;
  x:=public.hila_consultar_intento_prod(null,o);
  if x->>'reserva_id' is distinct from r::text then raise exception 'Consulta incorrecta'; end if;
  x:=public.hila_confirmar_pago_prod(i,o,pay,ref,2071000,2234816,1,true);
  if x->>'ok' is distinct from 'false' then raise exception 'Financiacion incompatible aceptada'; end if;
  x:=public.hila_confirmar_pago_prod(i,o,pay,ref,2071000,2234816,3,true);
  if x->>'ok' is distinct from 'true' or x->>'estado_reserva' is distinct from 'pagada' then raise exception 'Confirmación falló: %',x; end if;
  if (select count(*) from public.pagos where reserva_id=r and monto_centavos=2071000 and pagado_cliente_centavos=2234816)<>1
  or (select count(*) from public.participantes where reserva_id=r and estado='pendiente')<>2
  or (select count(*) from public.hila_lugares where reserva_id=r and estado='activo')<>4
  or public.hila_ocupacion(v)<>2 or public.hila_ocupacion(c)<>2 then raise exception 'Pago, participantes o cupos incorrectos'; end if;
  x:=public.hila_confirmar_pago_prod(i,o,pay,ref,2071000,2234816,3,true);
  if x->>'reintento' is distinct from 'true' or (select count(*) from public.pagos where reserva_id=r)<>1
  or (select count(*) from public.hila_lugares where reserva_id=r)<>4 then raise exception 'Pago duplicado'; end if;
  x:=public.hila_confirmar_pago_prod(i,o,pay||'X',ref,2071000,2234816,3,true);
  if x->>'ok' is distinct from 'false' then raise exception 'Segundo pago incompatible aceptado'; end if;
  raise exception using errcode='PZ005',message='ROLLBACK_REGRESION_005';
 exception when sqlstate 'PZ005' then
  get stacked diagnostics marca=message_text;
  if marca<>'ROLLBACK_REGRESION_005' then raise; end if;
 end;
 if exists(select 1 from public.hila_configuracion where ventas_habilitadas)
 or exists(select 1 from public.reservas) or exists(select 1 from public.hila_checkout_intentos)
 or exists(select 1 from public.pagos) or exists(select 1 from public.participantes) or exists(select 1 from public.hila_lugares)
 or exists(select 1 from public.salidas where id in (v,c)) then raise exception 'No se revirtió la regresion'; end if;
end $regresion$;

commit;
select 'HILA PROD: conciliacion atomica instalada; regresion OK' as resultado,
 (select ventas_habilitadas from public.hila_configuracion where id) as ventas_habilitadas,
 (select count(*) from public.reservas) as reservas,
 (select count(*) from public.pagos) as pagos,
 (select count(*) from public.participantes) as participantes,
 (select count(*) from public.hila_lugares) as lugares;
