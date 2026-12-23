-- HILA-dev exclusivamente. Instalar después de las migraciones 1-6.
-- Nueva ruta de QA: congela la selección y su precio antes de crear una orden.
-- No abre ventas ni reserva cupos, no contacta Mercado Pago.
begin;
do $$
begin
  if (select count(*) from public.salidas)<>4
    or exists(select 1 from public.salidas where venta_habilitada)
    or exists(select 1 from public.reservas where not es_prueba) then
    raise exception 'Checkout QA requiere cuatro salidas cerradas y ninguna reserva real';
  end if;
end $$;
create table public.intentos_checkout_qa(
  id uuid primary key,
  salidas uuid[] not null check (cardinality(salidas) between 1 and 4),
  cantidad integer not null check (cantidad between 1 and 6),
  cotizacion jsonb not null,
  total_centavos integer not null check(total_centavos>0),
  orden_id text unique check(orden_id ~ '^ORDTST[A-Z0-9]{1,64}$'),
  creado_en timestamptz not null default now(),
  confirmado_en timestamptz,
  check(confirmado_en is null or orden_id is not null)
);
alter table public.intentos_checkout_qa enable row level security;
revoke all on public.intentos_checkout_qa from public,anon,authenticated,service_role;

-- Helper privado: todas las operaciones QA comparten el bloqueo de registro.
create function public.hila_checkout_qa_bloquear()
returns void language plpgsql security invoker set search_path='' as $$
begin
  perform pg_advisory_xact_lock(884221170044::bigint);
  perform id from public.salidas order by id for share;
  if (select count(*) from public.salidas)<>4
    or exists(select 1 from public.salidas where venta_habilitada)
    or exists(select 1 from public.reservas where not es_prueba) then
    raise exception 'Checkout QA deshabilitado';
  end if;
end $$;
revoke all on function public.hila_checkout_qa_bloquear() from public,anon,authenticated,service_role;

create function public.hila_preparar_checkout_prueba(p_intento_id uuid,p_salidas uuid[],p_cantidad integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v public.intentos_checkout_qa%rowtype;
  ids uuid[];
  c jsonb;
begin
  if p_intento_id is null or p_salidas is null or cardinality(p_salidas) not between 1 and 4
    or array_position(p_salidas,null::uuid) is not null
    or p_cantidad is null or p_cantidad not between 1 and 6 then
    raise exception using errcode='22023',message='Selección de prueba inválida';
  end if;
  select array_agg(x order by x) into ids from unnest(p_salidas) u(x);
  if (select count(distinct x) from unnest(ids) u(x))<>cardinality(ids) then
    raise exception using errcode='22023',message='Salida repetida';
  end if;
  perform public.hila_checkout_qa_bloquear();
  select * into v from public.intentos_checkout_qa where id=p_intento_id for update;
  if found then
    if v.salidas is distinct from ids or v.cantidad is distinct from p_cantidad then
      raise exception using errcode='22023',message='Intento previamente asociado a otra selección';
    end if;
    return jsonb_build_object('intento_id',v.id,'cotizacion',v.cotizacion,'orden_id',v.orden_id,
      'confirmado',v.confirmado_en is not null,'reintento',true);
  end if;
  if exists(select 1 from public.reservas where id=p_intento_id) then
    raise exception using errcode='22023',message='Intento ya utilizado';
  end if;
  perform id from public.experiencias where id in
    (select experiencia_id from public.salidas where id=any(ids)) order by id for share;
  c:=public.hila_cotizar(ids,p_cantidad);
  if c->>'moneda' is distinct from 'MXN' or c->>'reservable' is distinct from 'false'
    or (c->>'total_centavos')::integer<=0 then
    raise exception 'Cotización QA inválida';
  end if;
  insert into public.intentos_checkout_qa(id,salidas,cantidad,cotizacion,total_centavos)
    values(p_intento_id,ids,p_cantidad,c,(c->>'total_centavos')::integer);
  return jsonb_build_object('intento_id',p_intento_id,'cotizacion',c,'orden_id',null,'confirmado',false,'reintento',false);
end $$;

create function public.hila_consultar_checkout_prueba(p_intento_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v public.intentos_checkout_qa%rowtype;
begin
  perform public.hila_checkout_qa_bloquear();
  select * into v from public.intentos_checkout_qa where id=p_intento_id;
  if not found then return jsonb_build_object('ok',false); end if;
  return jsonb_build_object('ok',true,'intento_id',v.id,'cotizacion',v.cotizacion,
    'orden_id',v.orden_id,'confirmado',v.confirmado_en is not null);
end $$;

-- Solo el backend debe invocar después de verificar la orden al proveedor.
create function public.hila_vincular_checkout_prueba(p_intento_id uuid,p_orden_id text,p_monto_centavos integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v public.intentos_checkout_qa%rowtype;
begin
  if p_orden_id is null or p_orden_id !~ '^ORDTST[A-Z0-9]{1,64}$' then
    raise exception using errcode='22023',message='Orden de prueba inválida';
  end if;
  perform public.hila_checkout_qa_bloquear();
  select * into v from public.intentos_checkout_qa where id=p_intento_id for update;
  if not found or v.total_centavos is distinct from p_monto_centavos
    or (v.orden_id is not null and v.orden_id is distinct from p_orden_id) then
    raise exception using errcode='22023',message='Orden e intento no coinciden';
  end if;
  if exists(select 1 from public.pagos where referencia_proveedor=p_orden_id and reserva_id<>p_intento_id)
    or exists(select 1 from public.intentos_checkout_qa where orden_id=p_orden_id and id<>p_intento_id)
    or (v.confirmado_en is null and exists(select 1 from public.reservas where id=p_intento_id)) then
    raise exception using errcode='22023',message='Orden ya asociada';
  end if;
  update public.intentos_checkout_qa set orden_id=p_orden_id where id=p_intento_id and orden_id is null;
  return jsonb_build_object('ok',true,'intento_id',v.id,'orden_id',p_orden_id,'total_centavos',v.total_centavos,
    'reintento',v.orden_id is not null);
end $$;

-- No valida por sí mismo Mercado Pago: solo después de consulta acreditada
-- contra proveedor, referencia, país, moneda, transacciones y reembolsos.
create function public.hila_confirmar_checkout_prueba(p_intento_id uuid,p_orden_id text,p_monto_centavos integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v public.intentos_checkout_qa%rowtype;
begin
  if p_orden_id is null or p_orden_id !~ '^ORDTST[A-Z0-9]{1,64}$' then
    raise exception using errcode='22023',message='Orden QA inválida';
  end if;
  perform public.hila_checkout_qa_bloquear();
  select * into v from public.intentos_checkout_qa where id=p_intento_id for update;
  if not found or v.orden_id is distinct from p_orden_id or v.total_centavos is distinct from p_monto_centavos then
    raise exception using errcode='22023',message='Orden e importe no vinculados al intento';
  end if;
  if v.confirmado_en is not null then
    if not exists(select 1 from public.reservas where id=v.id and es_prueba and estado='pagada'
          and cantidad=v.cantidad and total_centavos=v.total_centavos)
      or (select count(*) from public.pagos where reserva_id=v.id)<>1
      or not exists(select 1 from public.pagos where reserva_id=v.id and referencia_proveedor=v.orden_id
          and monto_centavos=v.total_centavos and estado='aprobado')
      or (select count(*) from public.detalle_reserva where reserva_id=v.id)<>cardinality(v.salidas)
      or exists(select 1 from jsonb_array_elements(v.cotizacion->'salidas') j(l)
        where not exists(select 1 from public.detalle_reserva d where d.reserva_id=v.id
          and d.salida_id=(l->>'salida_id')::uuid and d.cantidad=v.cantidad
          and d.precio_unitario_centavos=(l->>'precio_unitario_centavos')::integer))
      or (select count(*) from public.participantes where reserva_id=v.id)<>v.cantidad then
      raise exception using errcode='22023',message='Registro confirmado no consistente';
    end if;
    return jsonb_build_object('ok',true,'reserva_id',v.id,'es_prueba',true,'reserva_creada',false,
      'reintento',true,'estado','pagada','registro_participantes',v.cantidad,'formularios_habilitados',false);
  end if;
  if exists(select 1 from public.reservas where id=v.id)
    or exists(select 1 from public.pagos where referencia_proveedor=v.orden_id) then
    raise exception using errcode='22023',message='Reserva u orden previamente registrada';
  end if;
  insert into public.reservas(id,correo_comprador,cantidad,subtotal_centavos,descuento_pct,
    descuento_centavos,total_centavos,estado,pagada_en,es_prueba)
  values(v.id,'hila-qa@example.com',v.cantidad,(v.cotizacion->>'subtotal_centavos')::integer,
    (v.cotizacion->>'descuento_pct')::integer,(v.cotizacion->>'descuento_centavos')::integer,
    v.total_centavos,'pagada',now(),true);
  insert into public.detalle_reserva(reserva_id,salida_id,cantidad,precio_unitario_centavos)
    select v.id,(l->>'salida_id')::uuid,v.cantidad,(l->>'precio_unitario_centavos')::integer
    from jsonb_array_elements(v.cotizacion->'salidas') j(l);
  insert into public.pagos(reserva_id,referencia_proveedor,estado,monto_centavos,verificado_en)
    values(v.id,v.orden_id,'aprobado',v.total_centavos,now());
  insert into public.participantes(reserva_id,cantidad_reserva,numero)
    select v.id,v.cantidad,n from generate_series(1,v.cantidad) n;
  update public.intentos_checkout_qa set confirmado_en=now() where id=v.id;
  return jsonb_build_object('ok',true,'reserva_id',v.id,'es_prueba',true,'reserva_creada',true,
    'reintento',false,'estado','pagada','registro_participantes',v.cantidad,'formularios_habilitados',false);
end $$;
do $$
declare f text; r text;
begin
  foreach f in array array['public.hila_preparar_checkout_prueba(uuid,uuid[],integer)',
    'public.hila_consultar_checkout_prueba(uuid)','public.hila_vincular_checkout_prueba(uuid,text,integer)',
    'public.hila_confirmar_checkout_prueba(uuid,text,integer)'] loop
    execute 'revoke all on function '||f||' from public,anon,authenticated,service_role';
    execute 'grant execute on function '||f||' to service_role';
    foreach r in array array['anon','authenticated','service_role'] loop
      if has_function_privilege(r,f,'EXECUTE') is distinct from (r='service_role') then
        raise exception 'Permiso inesperado';
      end if;
    end loop;
  end loop;
  foreach r in array array['anon','authenticated','service_role'] loop
    if has_table_privilege(r,'public.intentos_checkout_qa','SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
      or has_function_privilege(r,'public.hila_checkout_qa_bloquear()','EXECUTE') then
      raise exception 'Acceso directo a intentos no permitido';
    end if;
  end loop;
end $$;
commit;
select 'Checkout múltiple QA instalado' as resultado,
  (select count(*) from public.intentos_checkout_qa) as intentos_checkout,
  (select count(*) from public.reservas where es_prueba) as reservas_prueba,
  (select count(*) from public.participantes where estado='completado') as completados,
  (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
