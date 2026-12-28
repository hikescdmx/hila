-- HILA QA: habilita checkout protegido para fechas originales y publicaciones sincronizadas.
-- Los intentos anteriores aún no resueltos se cuentan conservadoramente como apartados.
begin;
select public.hila_checkout_qa_bloquear();
create or replace function public.hila_catalogo_datos_qa()
returns table(salida_id uuid,experiencia_id text,nombre text,ubicacion text,fecha_salida date,fecha_regreso date,precio_centavos integer,capacidad integer,reservados bigint,disponibles bigint,origen text)
language plpgsql stable security definer set search_path='' as $$
begin
 if exists(select 1 from public.salidas s where s.venta_habilitada) or exists(select 1 from public.reservas r where not r.es_prueba) then raise exception 'Catálogo QA deshabilitado'; end if;
 return query
 with catalogo as (
 select s.id as id,s.id as base,s.experiencia_id,s.fecha_salida,s.fecha_regreso,e.precio_centavos,s.capacidad,'base_qa'::text as origen
 from public.salidas s join public.experiencias e on e.id=s.experiencia_id
 where not exists(select 1 from public.hila_catalogo_publicaciones_qa p where p.salida_base_id=s.id or (p.plan_id=s.id and p.salida_base_id is null))
 union all
 select p.plan_id,coalesce(p.salida_base_id,p.plan_id),p.experiencia_id,p.fecha_salida,p.fecha_regreso,p.precio_centavos,p.capacidad,case when p.salida_base_id is null then 'publicacion_nueva_qa'::text when exists(select 1 from public.salidas b where b.id=p.salida_base_id and b.fecha_salida=p.fecha_salida and b.fecha_regreso=p.fecha_regreso) then 'publicacion_base_qa'::text else 'publicacion_qa'::text end from public.hila_catalogo_publicaciones_qa p where p.estado_plan='abierta'
 )
 select c.id,c.experiencia_id,e.nombre,e.ubicacion,c.fecha_salida,c.fecha_regreso,c.precio_centavos,c.capacidad,
 coalesce(o.n,0)::bigint,greatest(0,c.capacidad::bigint-coalesce(o.n,0)-coalesce(a.n,0)-coalesce(k.n,0)),c.origen
 from catalogo c join public.experiencias e on e.id=c.experiencia_id
 left join lateral (select sum(d.cantidad)::bigint as n from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=c.base and r.es_prueba and r.estado='pagada') o on true
 left join lateral (select sum(x.cantidad)::bigint as n from public.hila_apartados_qa x where c.id=any(x.salidas) and x.cancelado_en is null and x.expira_en>statement_timestamp()) a on true
 left join lateral (select sum(i.cantidad)::bigint as n from public.intentos_checkout_qa i left join public.hila_checkout_dinamico_intentos_qa k on k.id=i.id where c.base=any(i.salidas) and i.confirmado_en is null and k.liberado_en is null) k on true
 where c.fecha_salida>=(now() at time zone 'America/Mexico_City')::date;
end $$;
create or replace function public.hila_preparar_checkout_dinamico_qa(p_intento_id uuid,p_salidas uuid[],p_cantidad integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare ids uuid[]; v public.intentos_checkout_qa%rowtype; c jsonb; lineas jsonb; fisicas uuid[]; anteriores uuid[];
begin
 if p_intento_id is null or p_salidas is null or cardinality(p_salidas) not between 1 and 4 or array_position(p_salidas,null::uuid) is not null or p_cantidad is null or p_cantidad not between 1 and 6 or (select count(distinct x) from unnest(p_salidas) u(x))<>cardinality(p_salidas) then raise exception 'Selección QA inválida'; end if;
 select array_agg(x order by x) into ids from unnest(p_salidas) u(x);
 perform public.hila_checkout_qa_bloquear();
 select * into v from public.intentos_checkout_qa where id=p_intento_id;
 if found then
  select array_agg((coalesce(l->>'catalogo_id',l->>'salida_id'))::uuid order by (coalesce(l->>'catalogo_id',l->>'salida_id'))::uuid) into anteriores from jsonb_array_elements(v.cotizacion->'salidas') j(l);
  if anteriores is distinct from ids or v.cantidad<>p_cantidad or not exists(select 1 from public.hila_checkout_dinamico_intentos_qa k where k.id=v.id and k.liberado_en is null) then raise exception 'Intento inválido o liberado'; end if;
  return jsonb_build_object('intento_id',v.id,'cotizacion',v.cotizacion,'orden_id',v.orden_id,'confirmado',v.confirmado_en is not null,'reintento',true);
 end if;
 if exists(select 1 from public.reservas where id=p_intento_id) then raise exception 'Intento ya usado'; end if;

 c:=public.hila_cotizar_dinamico_qa(ids,p_cantidad);
 if c->>'ok' is distinct from 'true' then return c; end if;
 if exists(select 1 from jsonb_array_elements(c->'salidas') j(l) where l->>'origen' not in ('base_qa','publicacion_nueva_qa','publicacion_base_qa')) then return jsonb_build_object('ok',false,'ambiente','prueba','error','La fecha original requiere una nueva publicación sincronizada.'); end if;
 select jsonb_agg(jsonb_build_object('catalogo_id',l->>'salida_id','salida_id',coalesce(p.salida_base_id,(l->>'salida_id')::uuid),'experiencia_id',l->>'experiencia_id','nombre',l->>'nombre','fecha_salida',l->>'fecha_salida','fecha_regreso',l->>'fecha_regreso','precio_unitario_centavos',(l->>'precio_centavos')::integer,'cantidad',p_cantidad,'venta_habilitada',false) order by l->>'salida_id') into lineas from jsonb_array_elements(c->'salidas') j(l) left join public.hila_catalogo_publicaciones_qa p on p.plan_id=(l->>'salida_id')::uuid;
 select array_agg((l->>'salida_id')::uuid order by (l->>'salida_id')::uuid) into fisicas from jsonb_array_elements(lineas) j(l);
 c:=jsonb_build_object('moneda','MXN','cantidad',p_cantidad,'subtotal_centavos',c->'subtotal_centavos','descuento_pct',c->'descuento_pct','descuento_centavos',c->'descuento_centavos','total_centavos',c->'total_centavos','reservable',false,'salidas',lineas);
 if (c->>'total_centavos')::bigint not between 1 and 2147483647 then raise exception 'Importe QA fuera de rango'; end if;
 insert into public.intentos_checkout_qa(id,salidas,cantidad,cotizacion,total_centavos) values(p_intento_id,fisicas,p_cantidad,c,(c->>'total_centavos')::integer);
 insert into public.hila_checkout_dinamico_intentos_qa(id) values(p_intento_id);
 return jsonb_build_object('intento_id',p_intento_id,'cotizacion',c,'orden_id',null,'confirmado',false,'reintento',false);
end $$;
create or replace function public.hila_confirmar_checkout_prueba(p_intento_id uuid,p_orden_id text,p_monto_centavos integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v public.intentos_checkout_qa%rowtype; dinamico public.hila_checkout_dinamico_intentos_qa%rowtype; pub public.hila_catalogo_publicaciones_qa%rowtype; linea jsonb; sold bigint; base public.salidas%rowtype; catalogo_id uuid; capacidad_v integer;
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
  select * into dinamico from public.hila_checkout_dinamico_intentos_qa where id=v.id;
  if found then
    if dinamico.liberado_en is not null then raise exception 'Pago tardío en intento liberado: requiere revisión'; end if;
    for linea in select value from jsonb_array_elements(v.cotizacion->'salidas') loop
      catalogo_id:=coalesce(linea->>'catalogo_id',linea->>'salida_id')::uuid;
      select * into pub from public.hila_catalogo_publicaciones_qa where plan_id=catalogo_id;
      if found then
        if pub.estado_plan<>'abierta' or pub.experiencia_id<>linea->>'experiencia_id' or pub.fecha_salida<>(linea->>'fecha_salida')::date or pub.fecha_regreso<>(linea->>'fecha_regreso')::date or coalesce(pub.salida_base_id,pub.plan_id)<>(linea->>'salida_id')::uuid then raise exception 'Publicación no coincide con el intento'; end if;
        capacidad_v:=pub.capacidad;
        if pub.salida_base_id is null then insert into public.salidas(id,experiencia_id,fecha_salida,fecha_regreso,capacidad,venta_habilitada) values(pub.plan_id,pub.experiencia_id,pub.fecha_salida,pub.fecha_regreso,pub.capacidad,false) on conflict(id) do nothing; end if;
      else
        if catalogo_id<>(linea->>'salida_id')::uuid or exists(select 1 from public.hila_catalogo_publicaciones_qa p where p.salida_base_id=catalogo_id) then raise exception 'Fecha histórica cambió'; end if;
        select capacidad into capacidad_v from public.salidas where id=catalogo_id;
      end if;
      select * into base from public.salidas where id=(linea->>'salida_id')::uuid;
      if not found or base.experiencia_id<>linea->>'experiencia_id' or base.fecha_salida<>(linea->>'fecha_salida')::date or base.fecha_regreso<>(linea->>'fecha_regreso')::date then raise exception 'Fecha física no coincide'; end if;
      select coalesce(sum(d.cantidad),0) into sold from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=base.id and r.es_prueba and r.estado='pagada';
      if capacidad_v is null or sold+v.cantidad>capacidad_v then raise exception 'Cupo insuficiente para confirmar pago: requiere revisión'; end if;
    end loop;
  else
    -- Legacy checkout orders are retained; do not exceed current available physical capacity.
    for linea in select value from jsonb_array_elements(v.cotizacion->'salidas') loop
      select * into base from public.salidas where id=(linea->>'salida_id')::uuid;
      if not found then raise exception 'Fecha histórica no encontrada'; end if;
      select coalesce(min(p.capacidad),base.capacidad) into capacidad_v from public.hila_catalogo_publicaciones_qa p where p.salida_base_id=base.id;
      select coalesce(sum(d.cantidad),0) into sold from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=base.id and r.es_prueba and r.estado='pagada';
      if sold+v.cantidad>capacidad_v then raise exception 'Cupo insuficiente para confirmar pago histórico: requiere revisión'; end if;
    end loop;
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
create or replace function public.hila_manager_publicar_plan_qa(p_id uuid,p_revision integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid; plan public.hila_plan_salidas_qa%rowtype; anterior public.hila_catalogo_publicaciones_qa%rowtype; nuevo public.hila_catalogo_publicaciones_qa%rowtype; sold bigint:=0; apartados bigint:=0; pendientes bigint:=0;
begin
 u:=public.hila_manager_autorizar_qa();
 perform public.hila_checkout_qa_bloquear();
 select * into plan from public.hila_plan_salidas_qa where id=p_id for update;
 if not found or plan.revision is distinct from p_revision then return jsonb_build_object('ok',false,'ambiente','prueba','error','El borrador cambió. Actualiza las experiencias.'); end if;
 if plan.estado_plan='abierta' and plan.fecha_salida<(clock_timestamp() at time zone 'America/Mexico_City')::date then return jsonb_build_object('ok',false,'ambiente','prueba','error','No se puede abrir una fecha pasada.'); end if;
 if plan.salida_base_id is not null then
  select coalesce(sum(d.cantidad),0) into sold from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=plan.salida_base_id and r.es_prueba and r.estado='pagada';
  if sold>plan.capacidad then return jsonb_build_object('ok',false,'ambiente','prueba','error','El cupo es inferior a los lugares reservados en QA.'); end if;
  if exists(select 1 from public.salidas s where s.id=plan.salida_base_id and (s.fecha_salida<>plan.fecha_salida or s.fecha_regreso<>plan.fecha_regreso)) then return jsonb_build_object('ok',false,'ambiente','prueba','error','Programa una fecha nueva para cambiar la salida original; conserva las fechas ya registradas.'); end if;
 end if;
 if exists(select 1 from public.hila_catalogo_publicaciones_qa p where p.experiencia_id=plan.experiencia_id and p.fecha_salida=plan.fecha_salida and p.plan_id<>plan.id)
 or exists(select 1 from public.salidas s where s.experiencia_id=plan.experiencia_id and s.fecha_salida=plan.fecha_salida and s.id is distinct from plan.salida_base_id and s.id<>plan.id) then return jsonb_build_object('ok',false,'ambiente','prueba','error','La fecha ya existe en el catálogo QA.'); end if;
 select * into anterior from public.hila_catalogo_publicaciones_qa where plan_id=plan.id;
 select coalesce(sum(a.cantidad),0) into apartados from public.hila_apartados_qa a where plan.id=any(a.salidas) and a.cancelado_en is null and a.expira_en>clock_timestamp();
 select coalesce(sum(i.cantidad),0) into pendientes from public.intentos_checkout_qa i left join public.hila_checkout_dinamico_intentos_qa k on k.id=i.id where coalesce(plan.salida_base_id,plan.id)=any(i.salidas) and i.confirmado_en is null and k.liberado_en is null;
 if pendientes>0 and anterior.revision is distinct from plan.revision then return jsonb_build_object('ok',false,'ambiente','prueba','error','Hay un checkout pendiente. Verifica su orden antes de publicar cambios.'); end if;
 if plan.salida_base_id is null then
  select coalesce(sum(d.cantidad),0) into sold from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=plan.id and r.es_prueba and r.estado='pagada';
  if sold>plan.capacidad or (sold>0 and (anterior.fecha_salida is distinct from plan.fecha_salida or anterior.fecha_regreso is distinct from plan.fecha_regreso)) then return jsonb_build_object('ok',false,'ambiente','prueba','error','La salida tiene reservas. No reduzcas el cupo por debajo de los vendidos ni cambies sus fechas.'); end if;
 end if;
 if apartados>0 and anterior.revision is distinct from plan.revision then return jsonb_build_object('ok',false,'ambiente','prueba','error','Hay apartados activos. Espera su vencimiento o libera los apartados de prueba antes de publicar cambios.'); end if;
 if anterior.revision=plan.revision then return jsonb_build_object('ok',true,'ambiente','prueba','revision',plan.revision,'reintento',true); end if;
 insert into public.hila_catalogo_publicaciones_qa(plan_id,salida_base_id,experiencia_id,fecha_salida,fecha_regreso,precio_centavos,capacidad,estado_plan,revision,publicado_por)
 values(plan.id,plan.salida_base_id,plan.experiencia_id,plan.fecha_salida,plan.fecha_regreso,plan.precio_centavos,plan.capacidad,plan.estado_plan,plan.revision,u)
 on conflict(plan_id) do update set fecha_salida=excluded.fecha_salida,fecha_regreso=excluded.fecha_regreso,precio_centavos=excluded.precio_centavos,capacidad=excluded.capacidad,estado_plan=excluded.estado_plan,revision=excluded.revision,publicado_por=u,publicado_en=clock_timestamp()
 returning * into nuevo;
 if plan.salida_base_id is null then update public.salidas set capacidad=plan.capacidad where id=plan.id; end if;
 insert into public.hila_plan_auditoria_qa(plan_id,usuario_id,cambio) values(plan.id,u,jsonb_build_object('accion','publicar_qa','anterior',to_jsonb(anterior),'nuevo',to_jsonb(nuevo)));
 return jsonb_build_object('ok',true,'ambiente','prueba','revision',nuevo.revision);
end $$;
create or replace function public.hila_preparar_checkout_prueba(p_intento_id uuid,p_salidas uuid[],p_cantidad integer)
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
  raise exception 'Nuevos intentos: usa checkout dinámico QA';
end $$;
create or replace function public.hila_manager_publicaciones_qa()
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 perform public.hila_manager_autorizar_qa();
 return jsonb_build_object('ok',true,'ambiente','prueba','publicaciones',
  (select coalesce(jsonb_agg(jsonb_build_object('plan_id',p.plan_id,'revision',p.revision,'estado_plan',p.estado_plan,'publicado_en',p.publicado_en,'reservados',(select coalesce(sum(d.cantidad),0) from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=coalesce(p.salida_base_id,p.plan_id) and r.es_prueba and r.estado='pagada'),'apartados_checkout',(select coalesce(sum(i.cantidad),0) from public.intentos_checkout_qa i left join public.hila_checkout_dinamico_intentos_qa k on k.id=i.id where coalesce(p.salida_base_id,p.plan_id)=any(i.salidas) and i.confirmado_en is null and k.liberado_en is null)) order by p.publicado_en desc),'[]'::jsonb) from public.hila_catalogo_publicaciones_qa p));
end $$;
create or replace function public.hila_registrar_pago_prueba(
  p_intento_id uuid, p_orden_id text, p_monto_centavos integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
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
  if (select count(*) from public.salidas s where not exists(select 1 from public.hila_catalogo_publicaciones_qa p where p.plan_id=s.id and p.salida_base_id is null))<>4 or
    exists(select 1 from public.salidas where venta_habilitada) or
    exists(select 1 from public.reservas where not es_prueba) then
    raise exception 'QA requiere cuatro salidas cerradas y ausencia de reservas comerciales';
  end if;
  perform e.id from public.experiencias e where e.id='kay' for share;
  select s.id into strict salida from public.salidas s
    join public.experiencias e on e.id=s.experiencia_id
    where not exists(select 1 from public.hila_catalogo_publicaciones_qa p where p.plan_id=s.id and p.salida_base_id is null) and s.experiencia_id='kay' and e.moneda='MXN' and e.precio_centavos=100000;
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
  if not exists(select 1 from public.hila_catalogo_datos_qa() c where c.salida_id=salida and c.disponibles>=1) then raise exception 'Pago histórico sin disponibilidad: revisión manual'; end if;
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
do $$
declare rowq record; idq uuid:=gen_random_uuid(); r jsonb; orden text:='ORDTST'||upper(replace(gen_random_uuid()::text,'-','')); qty integer:=1; n bigint; total integer;
begin
 begin
  select * into rowq from public.hila_catalogo_datos_qa() where origen in ('base_qa','publicacion_base_qa') and disponibles>=1 order by disponibles desc limit 1;
  if found then
   r:=public.hila_preparar_checkout_dinamico_qa(idq,array[rowq.salida_id],qty);
   total:=(r#>>'{cotizacion,total_centavos}')::integer;
   if total is distinct from rowq.precio_centavos then raise exception 'Precio histórico protegido incorrecto'; end if;
   select disponibles into n from public.hila_catalogo_datos_qa() where salida_id=rowq.salida_id;
   if n is distinct from rowq.disponibles-1 then raise exception 'No se protegió el cupo histórico'; end if;
   perform public.hila_vincular_checkout_prueba(idq,orden,total);
   r:=public.hila_confirmar_checkout_prueba(idq,orden,total);
   if r->>'reserva_creada' is distinct from 'true' then raise exception 'No confirmó compra ficticia'; end if;
   if public.hila_confirmar_checkout_prueba(idq,orden,total)->>'reintento' is distinct from 'true' then raise exception 'Confirmación no idempotente'; end if;
   select disponibles into n from public.hila_catalogo_datos_qa() where salida_id=rowq.salida_id;
   if n is distinct from rowq.disponibles-1 then raise exception 'Inventario final incorrecto'; end if;
  else
   raise notice 'No había una fecha original disponible para probar; revisar los intentos pendientes.';
  end if;
  raise sqlstate 'HA001' using message='Prueba revertida';
 exception when sqlstate 'HA001' then null; end;
 if exists(select 1 from public.salidas where venta_habilitada) or exists(select 1 from public.reservas where not es_prueba) or public.hila_catalogo_dinamico_qa()->>'pago_habilitado' is distinct from 'false' then raise exception 'QA debe permanecer cerrado'; end if;
end $$;
commit;
select 'Landing V2: catálogo original conectado a inventario QA. Sin ventas reales.' as resultado,
 (select count(*) from public.intentos_checkout_qa i left join public.hila_checkout_dinamico_intentos_qa k on k.id=i.id where i.confirmado_en is null and k.id is null) as intentos_historicos_pendientes;
