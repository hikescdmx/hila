-- HILA PROD 004: núcleo de apartados comerciales (sin iniciar pagos).
-- Ejecutar una sola vez, exclusivamente en Hila-prod.
-- No modifica el catálogo existente. No abre ventas. No llama a Mercado Pago.
begin;

do $preflight$
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and not ventas_habilitadas)
 or exists(select 1 from public.reservas)
 or exists(select 1 from public.pagos)
 or exists(select 1 from public.hila_lugares)
 or to_regclass('public.hila_checkout_intentos') is not null then
  raise exception 'Instalar 004 solamente en Hila-prod, sin reservas y con ventas cerradas';
 end if;
 if to_regprocedure('public.hila_cotizar_dinamico(uuid[],integer)') is null
 or to_regprocedure('public.hila_ocupacion(uuid)') is null
 or to_regprocedure('public.hila_manager_panel()') is null then
  raise exception 'Faltan migraciones de produccion anteriores';
 end if;
end $preflight$;

-- Identificador de idempotencia aparte del UUID de la reserva.
-- No se almacena ninguna tarjeta ni credencial del proveedor.
create table public.hila_checkout_intentos (
 id uuid primary key,
 reserva_id uuid not null unique references public.reservas(id),
 salidas uuid[] not null check(cardinality(salidas) between 1 and 4),
 estado text not null default 'preparado' check(estado in ('preparado','orden_creada','confirmado','liberado','revision')),
 orden_id text unique,
 referencia_externa text not null unique check(referencia_externa='hila-prod-'||id::text),
 cotizacion jsonb not null check(jsonb_typeof(cotizacion)='object'),
 creado_en timestamptz not null default now(),
 actualizado_en timestamptz not null default now(),
 check(estado not in ('orden_creada','confirmado') or orden_id is not null)
);
alter table public.hila_checkout_intentos enable row level security;
revoke all on table public.hila_checkout_intentos from public,anon,authenticated,service_role;

-- La intención conserva el nombre declarado del comprador sin confundirlo
-- con el del participante. El panel y conciliación se instalarán después.
alter table public.reservas add column nombre_comprador text
 check(nombre_comprador is null or char_length(btrim(nombre_comprador)) between 2 and 150);

create function public.hila_preparar_checkout_prod(
 p_intento_id uuid,p_salidas uuid[],p_cantidad integer,p_nombre text,p_correo text,p_total_esperado integer
) returns jsonb language plpgsql volatile security definer set search_path='' as $fn$
declare
 cfg boolean; ids uuid[]; n integer; nombre text; correo text;
 intento public.hila_checkout_intentos%rowtype; r public.reservas%rowtype; q jsonb; locked integer;
begin
 -- Interruptor obligatorio, aun para service_role y reintentos.
 select ventas_habilitadas into cfg from public.hila_configuracion where id and ambiente='produccion' for share;
 if cfg is distinct from true then
  return jsonb_build_object('ok',false,'error','Ventas cerradas.');
 end if;
 -- Una snapshot nueva después de adquirir los bloqueos es imprescindible.
 if current_setting('transaction_isolation') <> 'read committed' then
  raise exception 'Checkout requiere READ COMMITTED';
 end if;
 n:=cardinality(p_salidas);
 nombre:=btrim(p_nombre);
 correo:=lower(btrim(p_correo));
 if p_intento_id is null or n is null or n not between 1 and 4
 or p_cantidad is null or p_cantidad not between 1 and 6
 or array_position(p_salidas,null::uuid) is not null
 or (select count(distinct x) from unnest(p_salidas) as a(x))<>n
 or nombre is null or char_length(nombre) not between 2 and 150
 or correo is null or char_length(correo) not between 5 and 254
 or correo !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
 or p_total_esperado is null or p_total_esperado<=0 then
  return jsonb_build_object('ok',false,'error','Datos de reserva invalidos.');
 end if;
 select array_agg(x order by x) into ids from unnest(p_salidas) as a(x);
 -- Serializa reintentos del mismo identificador, incluso antes de insertar.
 perform pg_advisory_xact_lock(hashtextextended('hila-prod-checkout:'||p_intento_id::text,0));
 select * into intento from public.hila_checkout_intentos where id=p_intento_id for update;
 if found then
  select * into strict r from public.reservas where id=intento.reserva_id;
  if intento.salidas is distinct from ids or r.cantidad<>p_cantidad
  or r.nombre_comprador is distinct from nombre or r.correo_comprador<>correo or r.total_centavos<>p_total_esperado then
   return jsonb_build_object('ok',false,'error','La solicitud ya existe con datos diferentes.');
  end if;
  return jsonb_build_object('ok',true,'ambiente','produccion','intento_id',intento.id,'reserva_id',r.id,
    'estado',intento.estado,'orden_id',intento.orden_id,'referencia_externa',intento.referencia_externa,'cotizacion',intento.cotizacion,'reintento',true);
 end if;
 -- Bloquea todas las salidas en orden estable para impedir sobreventa.
 perform 1 from public.salidas where id=any(ids) order by id for update;
 get diagnostics locked = row_count;
 if locked<>n or exists(select 1 from public.salidas where id=any(ids) and
    (not venta_habilitada or estado_publicacion<>'abierta' or fecha_salida<(clock_timestamp() at time zone 'America/Mexico_City')::date)) then
  return jsonb_build_object('ok',false,'error','Salida no disponible para venta.');
 end if;
 -- Usa precios y descuentos del servidor; no confía en cantidades del navegador.
 q:=public.hila_cotizar_dinamico(ids,p_cantidad);
 if (q->>'ok') is distinct from 'true' or (q->>'total_centavos')::integer is distinct from p_total_esperado then
  return jsonb_build_object('ok',false,'error','Cambió el importe o el cupo. Vuelve a cotizar.');
 end if;
 insert into public.reservas(correo_comprador,nombre_comprador,cantidad,subtotal_centavos,descuento_pct,descuento_centavos,total_centavos,estado)
 values(correo,nombre,p_cantidad,(q->>'subtotal_centavos')::integer,(q->>'descuento_pct')::integer,(q->>'descuento_centavos')::integer,p_total_esperado,'pendiente')
 returning * into r;
 insert into public.detalle_reserva(reserva_id,salida_id,cantidad,precio_unitario_centavos)
 select r.id,s.id,p_cantidad,s.precio_centavos from public.salidas s where s.id=any(ids);
 -- Los pendientes consumen cupo en hila_ocupacion. No liberar por tiempo:
 -- un pago incierto deberá reconciliarse con Mercado Pago antes de liberar.
 insert into public.hila_checkout_intentos(id,reserva_id,salidas,referencia_externa,cotizacion)
 values(p_intento_id,r.id,ids,'hila-prod-'||p_intento_id::text,q) returning * into intento;
 return jsonb_build_object('ok',true,'ambiente','produccion','intento_id',intento.id,'reserva_id',r.id,
   'estado',intento.estado,'orden_id',null,'referencia_externa',intento.referencia_externa,'cotizacion',intento.cotizacion,'reintento',false);
end $fn$;

revoke all on function public.hila_preparar_checkout_prod(uuid,uuid[],integer,text,text,integer) from public,anon,authenticated,service_role;
grant execute on function public.hila_preparar_checkout_prod(uuid,uuid[],integer,text,text,integer) to service_role;

-- Prueba de regresión interna. Los datos sintéticos, incluyendo el cambio
-- temporal del interruptor, se revierten dentro de esta misma transacción.
do $regresion$
declare
 v uuid; c uuid; intento uuid:=gen_random_uuid(); respuesta jsonb;
 fecha date; marca text; n bigint;
begin
 if has_function_privilege('anon','public.hila_preparar_checkout_prod(uuid,uuid[],integer,text,text,integer)','EXECUTE')
 or has_function_privilege('authenticated','public.hila_preparar_checkout_prod(uuid,uuid[],integer,text,text,integer)','EXECUTE')
 or not has_function_privilege('service_role','public.hila_preparar_checkout_prod(uuid,uuid[],integer,text,text,integer)','EXECUTE')
 or has_table_privilege('anon','public.hila_checkout_intentos','SELECT,INSERT,UPDATE,DELETE')
 or has_table_privilege('authenticated','public.hila_checkout_intentos','SELECT,INSERT,UPDATE,DELETE')
 or has_table_privilege('service_role','public.hila_checkout_intentos','SELECT,INSERT,UPDATE,DELETE') then
  raise exception 'Permisos inesperados';
 end if;
 respuesta:=public.hila_preparar_checkout_prod(intento,array[gen_random_uuid()],1,'Prueba Interna','test@example.invalid',100);
 if (respuesta->>'ok') is distinct from 'false' or respuesta->>'error' is distinct from 'Ventas cerradas.' then
  raise exception 'Interruptor de ventas no bloquea checkout';
 end if;
 begin
  select d::date into fecha from generate_series(
    ((clock_timestamp() at time zone 'America/Mexico_City')::date+365)::timestamp,
    ((clock_timestamp() at time zone 'America/Mexico_City')::date+730)::timestamp,interval '1 day') d
  where not exists(select 1 from public.salidas s where s.experiencia_id in ('vf','col') and s.fecha_salida=d::date)
  order by d limit 1;
  if fecha is null then raise exception 'Sin fechas libres para regresion'; end if;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,capacidad,precio_centavos,estado_publicacion,venta_habilitada)
  values('vf',fecha,fecha,2,580000,'abierta',true) returning id into v;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,capacidad,precio_centavos,estado_publicacion,venta_habilitada)
  values('col',fecha,fecha,2,510000,'abierta',true) returning id into c;
  update public.hila_configuracion set ventas_habilitadas=true where id;
  respuesta:=public.hila_preparar_checkout_prod(intento,array[v,c],1,'Prueba Interna','test@example.invalid',1035500);
  if respuesta->>'ok' is distinct from 'true' or respuesta->>'reintento' is distinct from 'false' then
   raise exception 'Fallo reserva inicial: %',respuesta;
  end if;
  if public.hila_ocupacion(v)<>1 or public.hila_ocupacion(c)<>1 then raise exception 'Cupo incorrecto'; end if;
  respuesta:=public.hila_preparar_checkout_prod(intento,array[c,v],1,'Prueba Interna','test@example.invalid',1035500);
  if respuesta->>'ok' is distinct from 'true' or respuesta->>'reintento' is distinct from 'true' then raise exception 'Reintento no idempotente'; end if;
  select count(*) into n from public.reservas;
  if n<>1 or public.hila_ocupacion(v)<>1 or public.hila_ocupacion(c)<>1 then raise exception 'Reserva duplicada'; end if;
  respuesta:=public.hila_preparar_checkout_prod(intento,array[v,c],2,'Prueba Interna','test@example.invalid',2071000);
  if respuesta->>'ok' is distinct from 'false' then raise exception 'Reintento con datos distintos aceptado'; end if;
  respuesta:=public.hila_preparar_checkout_prod(gen_random_uuid(),array[v,c],2,'Prueba Dos','test2@example.invalid',2071000);
  if respuesta->>'ok' is distinct from 'false' then raise exception 'Sobreventa aceptada'; end if;
  respuesta:=public.hila_preparar_checkout_prod(gen_random_uuid(),array[v,c],1,'Prueba Dos','test2@example.invalid',1);
  if respuesta->>'ok' is distinct from 'false' then raise exception 'Importe alterado aceptado'; end if;
  respuesta:=public.hila_preparar_checkout_prod(gen_random_uuid(),array[v,v],1,'Prueba Dos','test2@example.invalid',580000);
  if respuesta->>'ok' is distinct from 'false' then raise exception 'Seleccion duplicada aceptada'; end if;
  respuesta:=public.hila_preparar_checkout_prod(gen_random_uuid(),array[v,c],1,'Prueba Dos','test2@example.invalid',1035500);
  if respuesta->>'ok' is distinct from 'true' or public.hila_ocupacion(v)<>2 or public.hila_ocupacion(c)<>2 then raise exception 'No se conservó el último cupo'; end if;
  if exists(select 1 from public.pagos) or exists(select 1 from public.participantes) or exists(select 1 from public.hila_lugares) then raise exception 'Se creó información de pago o participantes antes de confirmar'; end if;
  raise exception using errcode='PZ004',message='ROLLBACK_REGRESION_004';
 exception when sqlstate 'PZ004' then
  get stacked diagnostics marca=message_text;
  if marca<>'ROLLBACK_REGRESION_004' then raise; end if;
 end;
 if exists(select 1 from public.hila_configuracion where ventas_habilitadas)
 or exists(select 1 from public.reservas) or exists(select 1 from public.hila_checkout_intentos)
 or exists(select 1 from public.salidas where id in (v,c)) then
  raise exception 'Regresion no se revirtió';
 end if;
end $regresion$;

commit;
select 'HILA PROD: nucleo de reservas instalado; regresion OK' as resultado,
 (select ventas_habilitadas from public.hila_configuracion where id) as ventas_habilitadas,
 (select count(*) from public.reservas) as reservas,
 (select count(*) from public.hila_checkout_intentos) as intentos,
 (select count(*) from public.pagos) as pagos;
