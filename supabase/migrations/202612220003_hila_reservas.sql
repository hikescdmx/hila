-- HILA / fase 2.3. Instalar tras las primeras dos migraciones.
-- No habilita ventas ni crea reservas. Operación de reserva exclusiva de
-- pruebas SQL por ahora, sin permisos de ejecución de API de cliente.
begin;

create function public.hila_cotizar(p_salidas uuid[], p_cantidad integer)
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
    where d.salida_id=s.id and (r.estado='pagada' or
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

create function public.hila_crear_reserva_prueba(
  p_solicitud_id uuid, p_salidas uuid[], p_cantidad integer, p_correo text)
returns jsonb language plpgsql security invoker set search_path = '' as $$
declare
  c jsonb;
  anterior public.reservas%rowtype;
  ids_previos uuid[];
  ids_solicitados uuid[];
  correo text := lower(btrim(p_correo));
  vence timestamptz;
begin
  if p_solicitud_id is null or correo is null or char_length(correo)>254 or
    correo !~ '^[^@[:space:]]+@([^@[:space:]]+[.]test|example[.](com|net|org))$' then
    raise exception using errcode='22023',message='Usa un identificador y un correo ficticio de prueba';
  end if;
  if p_salidas is null or cardinality(p_salidas) not between 1 and 4 or
    array_position(p_salidas,null::uuid) is not null or p_cantidad is null or p_cantidad not between 1 and 6 then
    raise exception using errcode='22023',message='Selección inválida';
  end if;
  select array_agg(x order by x) into ids_solicitados from unnest(p_salidas) as u(x);
  -- Evita duplicar una solicitud reintentada. No es un token de acceso.
  perform pg_advisory_xact_lock(hashtextextended(p_solicitud_id::text,0));
  select * into anterior from public.reservas where id=p_solicitud_id;
  if found then
    select array_agg(salida_id order by salida_id) into ids_previos
    from public.detalle_reserva where reserva_id=p_solicitud_id;
    if anterior.correo_comprador<>correo or anterior.cantidad<>p_cantidad or ids_previos is distinct from ids_solicitados then
      raise exception using errcode='22023',message='Identificador ya utilizado con otros datos';
    end if;
    return jsonb_build_object('reserva_id',anterior.id,'estado',anterior.estado,
      'total_centavos',anterior.total_centavos,'expira_en',anterior.expira_en,'reintento',true);
  end if;
  -- Todas las operaciones de inventario futuras deben respetar estos bloqueos
  -- en el mismo orden, incluso pagos, expiraciones, cancelaciones y ajustes.
  perform s.id from public.salidas s where s.id=any(p_salidas) order by s.id for update;
  perform e.id from public.experiencias e where e.id in
    (select s.experiencia_id from public.salidas s where s.id=any(p_salidas))
    order by e.id for share;
  c := public.hila_cotizar(p_salidas,p_cantidad);
  if not (c->>'reservable')::boolean then
    raise exception using errcode='P0001',message='Venta deshabilitada o cupo insuficiente';
  end if;
  -- Retención provisional para QA. No apta para producción ni pagos diferidos.
  vence := now()+interval '15 minutes';
  insert into public.reservas(id,correo_comprador,cantidad,subtotal_centavos,descuento_pct,
    descuento_centavos,total_centavos,expira_en)
  values(p_solicitud_id,correo,p_cantidad,(c->>'subtotal_centavos')::integer,
    (c->>'descuento_pct')::integer,(c->>'descuento_centavos')::integer,
    (c->>'total_centavos')::integer,vence);
  insert into public.detalle_reserva(reserva_id,salida_id,cantidad,precio_unitario_centavos)
  select p_solicitud_id,(l->>'salida_id')::uuid,p_cantidad,(l->>'precio_unitario_centavos')::integer
  from jsonb_array_elements(c->'salidas') as j(l);
  -- No se crean pagos, ni se marca la reserva pagada, ni se habilita registro.
  return jsonb_build_object('reserva_id',p_solicitud_id,'estado','pendiente',
    'total_centavos',(c->>'total_centavos')::integer,'expira_en',vence,'reintento',false);
end $$;

revoke all on function public.hila_cotizar(uuid[],integer) from public,anon,authenticated,service_role;
grant execute on function public.hila_cotizar(uuid[],integer) to service_role;
revoke all on function public.hila_crear_reserva_prueba(uuid,uuid[],integer,text) from public,anon,authenticated,service_role;
-- La creación de prueba queda sólo para el propietario SQL, no se expone por API.
do $$
begin
  if has_function_privilege('anon','public.hila_cotizar(uuid[],integer)','EXECUTE')
    or has_function_privilege('authenticated','public.hila_cotizar(uuid[],integer)','EXECUTE')
    or has_function_privilege('anon','public.hila_crear_reserva_prueba(uuid,uuid[],integer,text)','EXECUTE')
    or has_function_privilege('authenticated','public.hila_crear_reserva_prueba(uuid,uuid[],integer,text)','EXECUTE')
    or has_function_privilege('service_role','public.hila_crear_reserva_prueba(uuid,uuid[],integer,text)','EXECUTE') then
    raise exception 'Permisos inesperados de ejecución';
  end if;
end $$;
commit;

select proname as funcion, has_function_privilege('anon',oid,'EXECUTE') as acceso_anon,
  has_function_privilege('authenticated',oid,'EXECUTE') as acceso_authenticated,
  has_function_privilege('service_role',oid,'EXECUTE') as acceso_service_role
from pg_proc where oid in ('public.hila_cotizar(uuid[],integer)'::regprocedure,
  'public.hila_crear_reserva_prueba(uuid,uuid[],integer,text)'::regprocedure)
order by proname;
