-- HILA QA: recuperar cupos por cancelación de algunos participantes en todas sus experiencias.
-- Los pagos originales permanecen intactos. Solo se aplica por autorización explícita de Manager.
begin;
select public.hila_checkout_qa_bloquear();
do $$ begin
 if not exists(select 1 from information_schema.columns where table_schema='public' and table_name='hila_reembolsos_qa' and column_name='tipo') then raise exception 'Instala primero la migración 202612290024'; end if;
end $$;
alter table public.participantes add column if not exists cancelado_qa boolean not null default false;
create table if not exists public.hila_cupos_cancelados_qa(
 reserva_id uuid not null,
 salida_id uuid not null,
 numero integer not null,
 solicitud_id uuid not null references public.hila_reembolsos_qa(solicitud_id),
 creado_en timestamptz not null default clock_timestamp(),
 primary key(reserva_id,salida_id,numero),
 foreign key(reserva_id,salida_id) references public.detalle_reserva(reserva_id,salida_id),
 foreign key(reserva_id,numero) references public.participantes(reserva_id,numero)
);
alter table public.hila_cupos_cancelados_qa enable row level security;
revoke all on public.hila_cupos_cancelados_qa from public,anon,authenticated,service_role;
create or replace function public.hila_cantidad_cancelada_qa(p_reserva uuid,p_salida uuid)
returns integer language sql stable security definer set search_path='' as $$
 select count(*)::integer from public.hila_cupos_cancelados_qa k where k.reserva_id=p_reserva and k.salida_id=p_salida
$$;
revoke all on function public.hila_cantidad_cancelada_qa(uuid,uuid) from public,anon,authenticated,service_role;
create or replace function public.hila_aplicar_parcial_interno_qa(p_id uuid,p_operador uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare f public.hila_reembolsos_qa; r public.reservas; c public.hila_cancelaciones_qa; ss uuid[]; nn integer[]; lugares integer; n integer; previo integer;
 fallo jsonb:=jsonb_build_object('ok',false,'ambiente','prueba');
begin
 perform public.hila_checkout_qa_bloquear();
 select * into f from public.hila_reembolsos_qa where solicitud_id=p_id for update;
 if f.solicitud_id is null or f.tipo<>'parcial' or f.estado<>'confirmado' or f.referencia_reembolso is null or f.confirmado_en is null
 or f.reembolso_mp_centavos is distinct from f.importe_centavos or f.importe_centavos>=f.precio_reserva_centavos
 then return fallo||jsonb_build_object('error','No existe una devolución parcial QA confirmada.'); end if;
 select * into r from public.reservas where id=f.reserva_id for update;
 if r.id is null or not r.es_prueba or r.estado<>'pagada' or r.total_centavos<>f.precio_reserva_centavos
 or not exists(select 1 from public.intentos_checkout_qa i where i.id=r.id and i.confirmado_en is not null and i.orden_id=f.orden_id and i.total_centavos=r.total_centavos)
 or (select count(*) from public.pagos p where p.reserva_id=r.id)<>1
 or not exists(select 1 from public.pagos p where p.reserva_id=r.id and p.estado='aprobado' and p.referencia_proveedor=f.orden_id and p.monto_centavos=r.total_centavos and p.verificado_en is not null)
 then return fallo||jsonb_build_object('error','Reserva o pago QA no coincide.'); end if;
 select * into c from public.hila_cancelaciones_qa where id=p_id;
 if c.reserva_id is distinct from r.id or c.estado<>'pendiente_revision' or c.estimacion->>'politica' is distinct from 'HILA-QA-v3'
 or c.solicitud->>'solucion' is distinct from 'reembolso' or (c.estimacion->>'total_estimado_centavos')::integer is distinct from f.importe_centavos
 then return fallo||jsonb_build_object('error','Solicitud QA no coincide.'); end if;
 select array_agg(x::uuid order by x::uuid) into ss from jsonb_array_elements_text(c.solicitud->'salidas') x;
 select array_agg(x::integer order by x::integer) into nn from jsonb_array_elements_text(c.solicitud->'numeros') x;
 -- Fase 1: cancelar un subconjunto de participantes en TODAS sus experiencias.
 if cardinality(nn) is null or cardinality(nn)<1 or cardinality(nn)>=r.cantidad
 or cardinality(ss) is null or cardinality(ss)<1
 or cardinality(ss) is distinct from (select count(*)::integer from public.detalle_reserva d where d.reserva_id=r.id)
 or cardinality(ss) is distinct from (select count(*)::integer from public.detalle_reserva d where d.reserva_id=r.id and d.salida_id=any(ss) and d.cantidad=r.cantidad)
 or cardinality(nn) is distinct from (select count(distinct v)::integer from unnest(nn) v)
 or cardinality(nn) is distinct from (select count(*)::integer from public.participantes p where p.reserva_id=r.id and p.numero=any(nn))
 then return fallo||jsonb_build_object('error','Esta fase solo recupera cupos de algunos participantes en todas las experiencias.'); end if;
 lugares:=cardinality(nn)*cardinality(ss);
 if lugares is distinct from (c.estimacion->>'lugares_afectados')::integer then return fallo||jsonb_build_object('error','Los lugares no coinciden con la estimación.'); end if;
 if f.aplicado_en is not null then
  if f.lugares_liberados is distinct from lugares or (select count(*) from public.hila_cupos_cancelados_qa k where k.solicitud_id=p_id)<>lugares
  or (select count(*) from public.participantes p where p.reserva_id=r.id and p.numero=any(nn) and p.cancelado_qa)<>cardinality(nn)
  then raise exception 'Conciliación parcial inconsistente'; end if;
  return jsonb_build_object('ok',true,'ambiente','prueba','lugares_liberados',lugares,'reintento',true,'tipo','parcial');
 end if;
 perform p.id from public.participantes p where p.reserva_id=r.id order by p.numero for update;
 if (select count(*) from public.participantes p where p.reserva_id=r.id)<>r.cantidad
 or exists(select 1 from public.participantes p where p.reserva_id=r.id and p.cancelado_qa)
 or exists(select 1 from public.hila_cupos_cancelados_qa k where k.reserva_id=r.id)
 then return fallo||jsonb_build_object('error','Esta reserva ya tiene cancelaciones aplicadas o no coincide.'); end if;
 insert into public.hila_cupos_cancelados_qa(reserva_id,salida_id,numero,solicitud_id)
 select r.id,salida,numero,p_id from unnest(ss) as s(salida) cross join unnest(nn) as p(numero);
 get diagnostics n=row_count;
 if n<>lugares then raise exception 'No se registraron todos los lugares'; end if;
 update public.participantes set cancelado_qa=true where reserva_id=r.id and numero=any(nn) and not cancelado_qa;
 get diagnostics n=row_count;
 if n<>cardinality(nn) then raise exception 'No se actualizaron todos los participantes'; end if;
 -- No se cambian importes originales ni se borra información de salud/compra.
 update public.hila_reembolsos_qa set aplicado_en=clock_timestamp(),aplicado_por=p_operador,lugares_liberados=lugares where solicitud_id=p_id;
 return jsonb_build_object('ok',true,'ambiente','prueba','lugares_liberados',lugares,'reintento',false,'tipo','parcial');
end $$;
revoke all on function public.hila_aplicar_parcial_interno_qa(uuid,uuid) from public,anon,authenticated,service_role;

create or replace function public.hila_manager_aplicar_reembolso_qa(p_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid; modo text;
begin
 u:=public.hila_manager_autorizar_qa();
 select tipo into modo from public.hila_reembolsos_qa where solicitud_id=p_id;
 if modo='parcial' then return public.hila_aplicar_parcial_interno_qa(p_id,u); end if;
 return public.hila_reembolso_aplicar_interno_qa(p_id,u);
end $$;
revoke all on function public.hila_manager_aplicar_reembolso_qa(uuid) from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_aplicar_reembolso_qa(uuid) to authenticated;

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
 left join lateral (select sum(d.cantidad-public.hila_cantidad_cancelada_qa(d.reserva_id,d.salida_id))::bigint as n from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=c.base and r.es_prueba and r.estado='pagada') o on true
 left join lateral (select sum(x.cantidad)::bigint as n from public.hila_apartados_qa x where c.id=any(x.salidas) and x.cancelado_en is null and x.expira_en>statement_timestamp()) a on true
 left join lateral (select sum(i.cantidad)::bigint as n from public.intentos_checkout_qa i left join public.hila_checkout_dinamico_intentos_qa k on k.id=i.id where c.base=any(i.salidas) and i.confirmado_en is null and k.liberado_en is null) k on true
 where c.fecha_salida>=(now() at time zone 'America/Mexico_City')::date;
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
      select coalesce(sum(d.cantidad-public.hila_cantidad_cancelada_qa(d.reserva_id,d.salida_id)),0) into sold from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=base.id and r.es_prueba and r.estado='pagada';
      if capacidad_v is null or sold+v.cantidad>capacidad_v then raise exception 'Cupo insuficiente para confirmar pago: requiere revisión'; end if;
    end loop;
  else
    -- Legacy checkout orders are retained; do not exceed current available physical capacity.
    for linea in select value from jsonb_array_elements(v.cotizacion->'salidas') loop
      select * into base from public.salidas where id=(linea->>'salida_id')::uuid;
      if not found then raise exception 'Fecha histórica no encontrada'; end if;
      select coalesce(min(p.capacidad),base.capacidad) into capacidad_v from public.hila_catalogo_publicaciones_qa p where p.salida_base_id=base.id;
      select coalesce(sum(d.cantidad-public.hila_cantidad_cancelada_qa(d.reserva_id,d.salida_id)),0) into sold from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=base.id and r.es_prueba and r.estado='pagada';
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
  select coalesce(sum(d.cantidad-public.hila_cantidad_cancelada_qa(d.reserva_id,d.salida_id)),0) into sold from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=plan.salida_base_id and r.es_prueba and r.estado='pagada';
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
  select coalesce(sum(d.cantidad-public.hila_cantidad_cancelada_qa(d.reserva_id,d.salida_id)),0) into sold from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=plan.id and r.es_prueba and r.estado='pagada';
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

create or replace function public.hila_manager_publicaciones_qa()
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 perform public.hila_manager_autorizar_qa();
 return jsonb_build_object('ok',true,'ambiente','prueba','publicaciones',
  (select coalesce(jsonb_agg(jsonb_build_object('plan_id',p.plan_id,'revision',p.revision,'estado_plan',p.estado_plan,'publicado_en',p.publicado_en,'reservados',(select coalesce(sum(d.cantidad-public.hila_cantidad_cancelada_qa(d.reserva_id,d.salida_id)),0) from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=coalesce(p.salida_base_id,p.plan_id) and r.es_prueba and r.estado='pagada'),'apartados_checkout',(select coalesce(sum(i.cantidad),0) from public.intentos_checkout_qa i left join public.hila_checkout_dinamico_intentos_qa k on k.id=i.id where coalesce(p.salida_base_id,p.plan_id)=any(i.salidas) and i.confirmado_en is null and k.liberado_en is null)) order by p.publicado_en desc),'[]'::jsonb) from public.hila_catalogo_publicaciones_qa p));
end $$;

create or replace function public.hila_manager_experiencias_qa()
returns jsonb language plpgsql security definer set search_path='' as $$
declare catalogo jsonb; salidas jsonb; planes jsonb;
begin
 perform public.hila_manager_autorizar_qa();
 select coalesce(jsonb_agg(jsonb_build_object('id',e.id,'nombre',e.nombre,'ubicacion',e.ubicacion,'precio_centavos',e.precio_centavos) order by e.nombre),'[]'::jsonb) into catalogo from public.experiencias e;
 select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'experiencia_id',s.experiencia_id,'fecha_salida',s.fecha_salida,'fecha_regreso',s.fecha_regreso,'precio_centavos',e.precio_centavos,'capacidad',s.capacidad,'venta_habilitada',s.venta_habilitada,'reservados',(select coalesce(sum(d.cantidad-public.hila_cantidad_cancelada_qa(d.reserva_id,d.salida_id)),0) from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=s.id and r.es_prueba and r.estado='pagada')) order by s.fecha_salida,s.id),'[]'::jsonb) into salidas from public.salidas s join public.experiencias e on e.id=s.experiencia_id where not exists(select 1 from public.hila_catalogo_publicaciones_qa p where p.plan_id=s.id and p.salida_base_id is null);
 select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'salida_base_id',p.salida_base_id,'experiencia_id',p.experiencia_id,'fecha_salida',p.fecha_salida,'fecha_regreso',p.fecha_regreso,'precio_centavos',p.precio_centavos,'capacidad',p.capacidad,'estado_plan',p.estado_plan,'revision',p.revision,'actualizado_en',p.actualizado_en) order by p.fecha_salida,p.id),'[]'::jsonb) into planes from public.hila_plan_salidas_qa p;
 return jsonb_build_object('ok',true,'ambiente','prueba','catalogo',catalogo,'salidas',salidas,'planes',planes);
end $$;

create or replace function public.hila_manager_guardar_salida_qa(p_id uuid,p_revision integer,p_salida_base_id uuid,p_experiencia_id text,p_fecha_salida date,p_fecha_regreso date,p_precio_centavos integer,p_capacidad integer,p_estado_plan text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid; anterior public.hila_plan_salidas_qa%rowtype; nuevo public.hila_plan_salidas_qa%rowtype; reservados bigint:=0;
begin
 u:=public.hila_manager_autorizar_qa();
 if p_revision is null or p_revision<0 or p_experiencia_id is null or p_fecha_salida is null or p_fecha_regreso is null
 or p_fecha_regreso<p_fecha_salida or p_fecha_salida<'2026-01-01'::date or p_fecha_regreso>'2100-12-31'::date
 or p_precio_centavos is null or p_precio_centavos not between 100 and 100000000
 or p_capacidad is null or p_capacidad not between 1 and 1000
 or p_estado_plan is null or p_estado_plan not in ('abierta','cerrada')
 or not exists(select 1 from public.experiencias where id=p_experiencia_id)
 then return jsonb_build_object('ok',false,'ambiente','prueba','error','Revisa las fechas, el precio y el cupo.'); end if;
 if p_salida_base_id is not null then
  if not exists(select 1 from public.salidas where id=p_salida_base_id and experiencia_id=p_experiencia_id)
  then return jsonb_build_object('ok',false,'ambiente','prueba','error','Salida original inválida.'); end if;
  select coalesce(sum(d.cantidad-public.hila_cantidad_cancelada_qa(d.reserva_id,d.salida_id)),0) into reservados from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=p_salida_base_id and r.es_prueba and r.estado='pagada';
  if p_capacidad<reservados then return jsonb_build_object('ok',false,'ambiente','prueba','error','El cupo planificado no puede ser inferior a los lugares ya reservados en prueba.'); end if;
 end if;
 if exists(select 1 from public.salidas s where s.experiencia_id=p_experiencia_id and s.fecha_salida=p_fecha_salida and s.id is distinct from p_salida_base_id and s.id is distinct from p_id)
 or exists(select 1 from public.hila_plan_salidas_qa p where p.experiencia_id=p_experiencia_id and p.fecha_salida=p_fecha_salida and p.id is distinct from p_id)
 then return jsonb_build_object('ok',false,'ambiente','prueba','error','Ya existe una salida o planificación para esa fecha.'); end if;
 if p_id is null then
  if p_revision<>0 or (p_salida_base_id is not null and exists(select 1 from public.hila_plan_salidas_qa where salida_base_id=p_salida_base_id))
  then return jsonb_build_object('ok',false,'ambiente','prueba','error','El borrador cambió. Actualiza el catálogo.'); end if;
  insert into public.hila_plan_salidas_qa(salida_base_id,experiencia_id,fecha_salida,fecha_regreso,precio_centavos,capacidad,estado_plan,creado_por,actualizado_por)
  values(p_salida_base_id,p_experiencia_id,p_fecha_salida,p_fecha_regreso,p_precio_centavos,p_capacidad,p_estado_plan,u,u) returning * into nuevo;
 else
  select * into anterior from public.hila_plan_salidas_qa where id=p_id for update;
  if not found or anterior.revision<>p_revision or anterior.salida_base_id is distinct from p_salida_base_id or anterior.experiencia_id<>p_experiencia_id
  then return jsonb_build_object('ok',false,'ambiente','prueba','error','El borrador cambió. Actualiza el catálogo.'); end if;
  update public.hila_plan_salidas_qa set fecha_salida=p_fecha_salida,fecha_regreso=p_fecha_regreso,precio_centavos=p_precio_centavos,capacidad=p_capacidad,estado_plan=p_estado_plan,revision=revision+1,actualizado_por=u,actualizado_en=clock_timestamp() where id=p_id returning * into nuevo;
 end if;
 insert into public.hila_plan_auditoria_qa(plan_id,usuario_id,cambio) values(nuevo.id,u,jsonb_build_object('anterior',case when p_id is null then null else to_jsonb(anterior) end,'nuevo',to_jsonb(nuevo)));
 return jsonb_build_object('ok',true,'ambiente','prueba','plan_id',nuevo.id,'revision',nuevo.revision);
end $$;

create or replace function public.hila_acceso_prueba_elegible(p_participante_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select (select count(*) from public.salidas s where not exists(select 1 from public.hila_catalogo_publicaciones_qa p where p.plan_id=s.id and p.salida_base_id is null))=4
    and not exists(select 1 from public.salidas where venta_habilitada)
    and not exists(select 1 from public.reservas where not es_prueba)
    and exists (
      select 1 from public.participantes p
      join public.reservas r on r.id=p.reserva_id
      where p.id=p_participante_id and p.estado='pendiente' and not p.cancelado_qa
        and r.es_prueba and r.estado='pagada' and r.pagada_en is not null
        and (select count(*) from public.pagos z where z.reserva_id=r.id)=1
        and exists(select 1 from public.pagos z where z.reserva_id=r.id
          and z.estado='aprobado' and z.verificado_en is not null
          and z.proveedor='mercado_pago' and z.referencia_proveedor ~ '^ORDTST[A-Z0-9]{1,64}$'
          and z.moneda=r.moneda and z.monto_centavos=r.total_centavos)
    );
$$;

create or replace function public.hila_manager_cancelacion_contexto_qa(p_reserva_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r public.reservas; salidas jsonb; personas jsonb; casos jsonb;
begin
 perform public.hila_manager_autorizar_qa();
 r:=public.hila_cancelacion_reserva_qa(p_reserva_id);
 if r.id is null then
  select v.* into r from public.reservas v join public.hila_reembolsos_qa f on f.reserva_id=v.id
  where v.id=p_reserva_id and v.es_prueba and v.estado='reembolsada' and f.estado='confirmado' and f.aplicado_en is not null
  and exists(select 1 from public.pagos pg where pg.reserva_id=v.id and pg.referencia_proveedor=f.orden_id and pg.estado='reembolsado' and pg.monto_centavos=v.total_centavos);
 end if;
 if r.id is null then return jsonb_build_object('ok',false,'ambiente','prueba','error','Reserva QA no elegible.'); end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'nombre',e.nombre,'fecha',s.fecha_salida,'precio_centavos',d.precio_unitario_centavos) order by s.fecha_salida,s.id),'[]') into salidas
 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id where d.reserva_id=r.id;
 select coalesce(jsonb_agg(jsonb_build_object('numero',p.numero,'estado',case when p.cancelado_qa then 'cancelado' else p.estado end) order by p.numero),'[]') into personas
 from public.participantes p where p.reserva_id=r.id;
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'estado',c.estado,'creado_en',c.creado_en,'solicitud',c.solicitud,'estimacion',c.estimacion,'reembolso',(select jsonb_build_object('estado',f.estado,'tipo',f.tipo,'precio_reserva_centavos',f.precio_reserva_centavos,'importe_centavos',f.importe_centavos,'creado_en',f.creado_en,'confirmado_en',f.confirmado_en,'pagado_mp_centavos',f.pagado_mp_centavos,'mensualidades_mp',f.mensualidades_mp,'reembolso_mp_centavos',f.reembolso_mp_centavos,'aplicado_en',f.aplicado_en,'lugares_liberados',f.lugares_liberados) from public.hila_reembolsos_qa f where f.solicitud_id=c.id)) order by c.creado_en desc),'[]') into casos
 from (select * from public.hila_cancelaciones_qa where reserva_id=r.id order by creado_en desc limit 20) c;
 return jsonb_build_object('ok',true,'ambiente','prueba','total_centavos',r.total_centavos,'estado_reserva',r.estado,'reembolsos_parciales_qa',true,'aplicar_cupos_parciales_qa',true,'fecha_pago',(r.pagada_en at time zone 'America/Mexico_City')::date,'hoy',(now() at time zone 'America/Mexico_City')::date,'salidas',salidas,'participantes',personas,'casos',casos);
end $$;

create or replace function public.hila_manager_panel_qa()
returns jsonb language plpgsql security definer set search_path='' as $$
declare rows jsonb; stats jsonb;
begin
 perform public.hila_manager_autorizar_qa();
 with elegibles as (
   select r.id,r.cantidad,r.total_centavos,r.pagada_en,r.estado from public.reservas r
   join public.intentos_checkout_qa i on i.id=r.id and i.confirmado_en is not null
   where r.es_prueba and ((r.estado='pagada' and exists(select 1 from public.pagos p where p.reserva_id=r.id and p.estado='aprobado' and p.verificado_en is not null and p.referencia_proveedor=i.orden_id and p.monto_centavos=r.total_centavos))
    or (r.estado='reembolsada' and exists(select 1 from public.hila_reembolsos_qa f join public.pagos p on p.reserva_id=f.reserva_id and p.referencia_proveedor=f.orden_id where f.reserva_id=r.id and f.estado='confirmado' and f.aplicado_en is not null and p.estado='reembolsado' and p.monto_centavos=r.total_centavos and f.orden_id=i.orden_id)))
 ), recientes as (select * from elegibles order by pagada_en desc,id limit 100)
 select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'cantidad',r.cantidad,'total_centavos',r.total_centavos,'pagada_en',r.pagada_en,'estado',r.estado,'cantidad_activa',(select count(*) from public.participantes p where p.reserva_id=r.id and not p.cancelado_qa),'reembolso_parcial_centavos',coalesce((select f.importe_centavos from public.hila_reembolsos_qa f where f.reserva_id=r.id and f.tipo='parcial' and f.estado='confirmado' and f.aplicado_en is not null),0),
  'experiencias',(select coalesce(jsonb_agg(jsonb_build_object('nombre',e.nombre,'fecha',s.fecha_salida) order by s.fecha_salida,e.nombre),'[]'::jsonb) from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id where d.reserva_id=r.id),
  'participantes',(select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'numero',p.numero,'estado',case when p.cancelado_qa then 'cancelado' else p.estado end) order by p.numero),'[]'::jsonb) from public.participantes p where p.reserva_id=r.id),
  'correos_enviados',(select count(*) from public.correos_qa c where c.reserva_id=r.id and c.estado='enviado')
 ) order by r.pagada_en desc,r.id),'[]'::jsonb) into rows from recientes r;
 with elegibles as (
  select r.id,(select count(*) from public.participantes p where p.reserva_id=r.id and not p.cancelado_qa) as cantidad,r.total_centavos-coalesce((select f.importe_centavos from public.hila_reembolsos_qa f where f.reserva_id=r.id and f.tipo='parcial' and f.estado='confirmado' and f.aplicado_en is not null),0) as total_centavos from public.reservas r join public.intentos_checkout_qa i on i.id=r.id and i.confirmado_en is not null
  where r.es_prueba and r.estado='pagada' and exists(select 1 from public.pagos p where p.reserva_id=r.id and p.estado='aprobado' and p.verificado_en is not null and p.referencia_proveedor=i.orden_id and p.monto_centavos=r.total_centavos)
 )
 select jsonb_build_object('reservas',count(*),'total_centavos',coalesce(sum(e.total_centavos),0),'lugares',coalesce(sum(e.cantidad),0),
 'completados',(select count(*) from public.participantes p join elegibles v on v.id=p.reserva_id where p.estado='completado' and not p.cancelado_qa)) into stats from elegibles e;
 return jsonb_build_object('ok',true,'ambiente','prueba','metricas',stats,'reservas',rows);
end $$;

create or replace function public.hila_preparar_correos_qa(p_reserva_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v public.intentos_checkout_qa%rowtype; n integer; completos integer;
begin
 perform public.hila_checkout_qa_bloquear();
 -- Los correos originales no representan el grupo modificado; pausa solo esa reserva hasta el flujo de cancelación.
 if exists(select 1 from public.participantes where reserva_id=p_reserva_id and cancelado_qa) then return jsonb_build_object('ok',false,'revision_cancelacion',true); end if;
 select * into v from public.intentos_checkout_qa where id=p_reserva_id and confirmado_en is not null;
 if not found or not exists(select 1 from public.reservas where id=p_reserva_id and es_prueba and estado='pagada' and cantidad=v.cantidad and total_centavos=v.total_centavos)
   or (select count(*) from public.pagos where reserva_id=p_reserva_id)<>1
   or not exists(select 1 from public.pagos where reserva_id=p_reserva_id and estado='aprobado' and referencia_proveedor=v.orden_id and monto_centavos=v.total_centavos and verificado_en is not null) then
   return jsonb_build_object('ok',false);
 end if;
 select count(*),count(*) filter(where estado='completado') into n,completos from public.participantes where reserva_id=p_reserva_id;
 if n<>v.cantidad then return jsonb_build_object('ok',false); end if;
 insert into public.correos_qa(reserva_id,tipo,numero) values(p_reserva_id,'compra_confirmada',0) on conflict do nothing;
 insert into public.correos_qa(reserva_id,tipo,numero) select p_reserva_id,'registro_individual',numero from public.participantes where reserva_id=p_reserva_id and estado='completado' on conflict do nothing;
 if completos=n then
   insert into public.correos_qa(reserva_id,tipo,numero) values(p_reserva_id,'grupo_listo',0) on conflict do nothing;
 end if;
 return jsonb_build_object('ok',true,'ambiente','prueba','cantidad',n,'completos',completos,
  'pendientes',(select count(*) from public.correos_qa where reserva_id=p_reserva_id and estado='pendiente'),
  'enviados',(select count(*) from public.correos_qa where reserva_id=p_reserva_id and estado='enviado'),
  'revision',(select count(*) from public.correos_qa where reserva_id=p_reserva_id and estado in ('revision','enviando')));
end $$;

create or replace function public.hila_correos_auto_siguiente_qa()
returns jsonb language plpgsql security definer set search_path='' as $$
declare rid uuid;
begin
 perform public.hila_checkout_qa_bloquear();
 -- Retain the same conservative cap used by hila_reclamar_correo_qa.
 if (select count(*) from public.correos_qa where reclamado_en>=clock_timestamp()-interval '24 hours')>=20 then
  return jsonb_build_object('ok',true,'ambiente','prueba','sin_pendientes',true,'limite_qa',true);
 end if;
 select e.reserva_id into rid
 from public.correos_qa e
 join public.intentos_checkout_qa i on i.id=e.reserva_id
 join public.reservas r on r.id=e.reserva_id
 join public.hila_correos_auto_control_qa c on c.singleton
 where e.estado='pendiente' and i.confirmado_en>=c.activo_desde
  and r.es_prueba and r.estado='pagada' and not exists(select 1 from public.participantes p where p.reserva_id=r.id and p.cancelado_qa)
  and r.cantidad=i.cantidad and r.total_centavos=i.total_centavos
  and exists(select 1 from public.pagos p where p.reserva_id=r.id and p.estado='aprobado' and p.referencia_proveedor=i.orden_id and p.monto_centavos=i.total_centavos and p.verificado_en is not null)
 order by e.creado_en,e.id limit 1;
 if not found then
  return jsonb_build_object('ok',true,'ambiente','prueba','sin_pendientes',true);
 end if;
 return jsonb_build_object('ok',true,'ambiente','prueba','reserva_id',rid);
end $$;

-- No se puede mostrar ficha de participante cancelado por el flujo activo de Manager.
create or replace function public.hila_manager_ficha_qa(p_participante_id uuid,p_accion text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid; ficha jsonb;
begin
 u:=public.hila_manager_autorizar_qa();
 if p_accion is null or p_accion not in ('consultar','exportar') then raise exception using errcode='22023',message='Acción inválida'; end if;
 select jsonb_build_object(
 'numero',p.numero,'nombre',p.nombre,'apellido',p.apellido,'correo',p.correo,'celular',p.celular,'mayor_de_edad',p.mayor_de_edad,'marketing',p.marketing,'fotos',p.fotos,'completado_en',p.completado_en,
 'seguro_gastos_medicos',f.seguro_gastos_medicos,'experiencia_previa',f.experiencia_previa,'condicion_fisica',f.condicion_fisica,'padecimientos_cirugias',f.padecimientos_cirugias,'alergias',f.alergias,'estatura_cm',f.estatura_cm,'peso_kg',f.peso_kg,'tipo_sangre',f.tipo_sangre,
 'contacto_emergencia',c.nombre,'telefono_emergencia',c.celular,'contacto_informado',c.contacto_informado,
 'aviso_version',p.aviso_version,'aviso_aceptado_en',p.aviso_aceptado_en,'consentimiento_version',f.consentimiento_version,'consentimiento_otorgado_en',f.consentimiento_otorgado_en
 ) into ficha
 from public.participantes p join public.reservas r on r.id=p.reserva_id
 join public.intentos_checkout_qa i on i.id=r.id and i.confirmado_en is not null
 join public.fichas_salud f on f.participante_id=p.id and f.consentimiento_revocado_en is null
 join public.contactos_emergencia c on c.participante_id=p.id
 where p.id=p_participante_id and p.estado='completado' and not p.cancelado_qa and r.es_prueba and r.estado='pagada'
 and exists(select 1 from public.pagos pg where pg.reserva_id=r.id and pg.estado='aprobado' and pg.verificado_en is not null and pg.referencia_proveedor=i.orden_id and pg.monto_centavos=r.total_centavos);
 if ficha is null then return jsonb_build_object('ok',false,'ambiente','prueba'); end if;
 insert into public.hila_manager_auditoria_qa(usuario_id,participante_id,accion) values(u,p_participante_id,p_accion);
 return jsonb_build_object('ok',true,'ambiente','prueba','ficha',ficha);
end $$;

do $$ begin
 if has_table_privilege('authenticated','public.hila_cupos_cancelados_qa','SELECT,INSERT,UPDATE,DELETE')
 or has_function_privilege('authenticated','public.hila_aplicar_parcial_interno_qa(uuid,uuid)','EXECUTE')
 or has_function_privilege('anon','public.hila_manager_aplicar_reembolso_qa(uuid)','EXECUTE')
 then raise exception 'Permisos inesperados'; end if;
 perform public.hila_checkout_qa_bloquear();
end $$;
commit;
select 'Recuperación parcial QA instalada. Sin dinero real.' as resultado,
 (select count(*) from public.hila_reembolsos_qa where tipo='parcial' and estado='confirmado' and aplicado_en is null) as parciales_pendientes,
 (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
