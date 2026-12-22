-- HILA-dev solamente. Ejecutar una vez, después de las migraciones 1–3.
-- No crea registros al instalar, no habilita ventas ni formularios.
begin;
do $$
begin
  if exists(select 1 from public.reservas) or exists(select 1 from public.pagos)
    or exists(select 1 from public.participantes)
    or (select count(*) from public.salidas)<>4
    or exists(select 1 from public.salidas where venta_habilitada) then
    raise exception 'Instalación QA requiere proyecto vacío y cuatro salidas cerradas';
  end if;
end $$;
alter table public.reservas add column es_prueba boolean not null default false;

-- Las reservas de prueba nunca afectan la disponibilidad comercial.
create or replace function public.hila_cotizar(p_salidas uuid[], p_cantidad integer)
returns jsonb language plpgsql security invoker set search_path = '' as $$
declare
  n integer;
  distintos integer;
  n_experiencias integer;
  subtotal bigint;
  pct integer;
  descuento bigint;
  lineas jsonb;
  disponibles boolean;
begin
  n := cardinality(p_salidas);
  if n is null or n < 1 or n > 4 or p_cantidad is null or p_cantidad not between 1 and 6
    or array_position(p_salidas,null::uuid) is not null then
    raise exception using errcode='22023', message='Selecciona entre 1 y 4 salidas y entre 1 y 6 personas';
  end if;
  select count(distinct x) into distintos from unnest(p_salidas) as u(x);
  if distintos <> n then
    raise exception using errcode='22023', message='No se permiten salidas duplicadas';
  end if;
  select count(*), count(distinct s.experiencia_id), sum(e.precio_centavos::bigint*p_cantidad),
    coalesce(bool_and(s.venta_habilitada and s.fecha_salida >= (now() at time zone 'America/Mexico_City')::date and
      s.capacidad-coalesce(o.ocupados,0)>=p_cantidad),false),
    jsonb_agg(jsonb_build_object(
      'salida_id',s.id,'experiencia_id',e.id,'nombre',e.nombre,
      'fecha_salida',s.fecha_salida,'fecha_regreso',s.fecha_regreso,
      'precio_unitario_centavos',e.precio_centavos,'cantidad',p_cantidad,
      'lugares_disponibles',greatest(0,s.capacidad-coalesce(o.ocupados,0)),
      'venta_habilitada',s.venta_habilitada
    ) order by s.id)
  into distintos,n_experiencias,subtotal,disponibles,lineas
  from public.salidas s join public.experiencias e on e.id=s.experiencia_id
  left join lateral (
    select sum(d.cantidad)::bigint as ocupados
    from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id
    where d.salida_id=s.id and not r.es_prueba and (r.estado='pagada' or
      (r.estado='pendiente' and (r.expira_en is null or r.expira_en>now())))
  ) o on true
  where s.id=any(p_salidas);
  if distintos <> n or n_experiencias <> n then
    raise exception using errcode='22023', message='Salida inexistente o experiencia repetida';
  end if;
  pct := case n when 2 then 5 when 3 then 8 when 4 then 10 else 0 end;
  descuento := round(subtotal::numeric*pct/100)::bigint;
  if subtotal > 2147483647 then
    raise exception using errcode='22023', message='Importe fuera del rango admitido';
  end if;
  return jsonb_build_object('moneda','MXN','cantidad',p_cantidad,'subtotal_centavos',subtotal,
    'descuento_pct',pct,'descuento_centavos',descuento,'total_centavos',subtotal-descuento,
    'reservable',disponibles,'salidas',lineas);
end $$;

-- Esta operación recibe datos previamente verificados en servidor.
-- No es una verificación de Mercado Pago por sí misma y no es para producción.
create function public.hila_registrar_pago_prueba(
  p_intento_id uuid, p_orden_id text, p_monto_centavos integer)
returns jsonb language plpgsql security invoker set search_path = '' as $$
declare
  salida uuid;
  anterior public.reservas%rowtype;
  pago public.pagos%rowtype;
  participante uuid;
begin
  if p_intento_id is null or p_orden_id is null or
    p_orden_id !~ '^ORDTST[A-Z0-9]{1,64}$' or p_monto_centavos is distinct from 100000 then
    raise exception using errcode='22023',message='Solo orden QA de 1000 MXN';
  end if;
  -- Serializar esta operación de QA y mantener cerrado el catálogo.
  perform pg_advisory_xact_lock(884221170044::bigint);
  perform s.id from public.salidas s order by s.id for update;
  if (select count(*) from public.salidas)<>4 or
    exists(select 1 from public.salidas where venta_habilitada) or
    exists(select 1 from public.reservas where not es_prueba) then
    raise exception 'QA requiere cuatro salidas cerradas y ausencia de reservas comerciales';
  end if;
  perform e.id from public.experiencias e where e.id='kay' for share;
  select s.id into strict salida from public.salidas s
    join public.experiencias e on e.id=s.experiencia_id
    where s.experiencia_id='kay' and e.moneda='MXN' and e.precio_centavos=100000;
  select * into anterior from public.reservas where id=p_intento_id;
  if found then
    select * into pago from public.pagos where referencia_proveedor=p_orden_id;
    if not anterior.es_prueba or anterior.estado<>'pagada' or anterior.total_centavos<>p_monto_centavos
      or pago.id is null or pago.reserva_id<>p_intento_id or pago.estado<>'aprobado' or pago.monto_centavos<>p_monto_centavos
      or (select count(*) from public.detalle_reserva where reserva_id=p_intento_id)<>1
      or not exists(select 1 from public.detalle_reserva where reserva_id=p_intento_id and salida_id=salida and cantidad=1 and precio_unitario_centavos=100000)
      or (select count(*) from public.pagos where reserva_id=p_intento_id)<>1
      or (select count(*) from public.participantes where reserva_id=p_intento_id)<>1 then
      raise exception using errcode='22023',message='Conflicto de reserva u orden QA';
    end if;
    return jsonb_build_object('reserva_id',p_intento_id,'es_prueba',true,'reserva_creada',false,
      'reintento',true,'estado','pagada','registro_participantes',1,'formularios_habilitados',false);
  end if;
  if exists(select 1 from public.pagos where referencia_proveedor=p_orden_id) then
    raise exception using errcode='22023',message='Orden QA ya asociada a otro intento';
  end if;
  insert into public.reservas(id,correo_comprador,cantidad,subtotal_centavos,descuento_pct,
    descuento_centavos,total_centavos,estado,pagada_en,es_prueba)
  values(p_intento_id,'hila-qa@example.com',1,100000,0,0,100000,'pagada',now(),true);
  insert into public.detalle_reserva(reserva_id,salida_id,cantidad,precio_unitario_centavos)
  values(p_intento_id,salida,1,100000);
  insert into public.pagos(reserva_id,referencia_proveedor,estado,monto_centavos,verificado_en)
  values(p_intento_id,p_orden_id,'aprobado',100000,now());
  insert into public.participantes(reserva_id,cantidad_reserva,numero)
  values(p_intento_id,1,1) returning id into participante;
  return jsonb_build_object('reserva_id',p_intento_id,'es_prueba',true,'reserva_creada',true,
    'reintento',false,'estado','pagada','registro_participantes',1,'formularios_habilitados',false);
end $$;

revoke all on function public.hila_registrar_pago_prueba(uuid,text,integer) from public,anon,authenticated,service_role;
grant execute on function public.hila_registrar_pago_prueba(uuid,text,integer) to service_role;
do $$
begin
  if has_function_privilege('anon','public.hila_registrar_pago_prueba(uuid,text,integer)','EXECUTE')
    or has_function_privilege('authenticated','public.hila_registrar_pago_prueba(uuid,text,integer)','EXECUTE')
    or not has_function_privilege('service_role','public.hila_registrar_pago_prueba(uuid,text,integer)','EXECUTE')
    or exists(select 1 from public.salidas where venta_habilitada) then
    raise exception 'Permisos inesperados o ventas abiertas';
  end if;
end $$;
commit;

select proname as funcion,
  has_function_privilege('anon',oid,'EXECUTE') as acceso_anon,
  has_function_privilege('authenticated',oid,'EXECUTE') as acceso_authenticated,
  has_function_privilege('service_role',oid,'EXECUTE') as acceso_service_role
from pg_proc where oid='public.hila_registrar_pago_prueba(uuid,text,integer)'::regprocedure;
