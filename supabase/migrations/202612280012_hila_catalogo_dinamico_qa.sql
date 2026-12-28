-- HILA QA: publicación y cotización visual de salidas. NO habilita Mercado Pago ni ventas.
begin;
select public.hila_checkout_qa_bloquear();
create table if not exists public.hila_catalogo_publicaciones_qa (
 plan_id uuid primary key references public.hila_plan_salidas_qa(id),
 salida_base_id uuid unique references public.salidas(id),
 experiencia_id text not null references public.experiencias(id),
 fecha_salida date not null,
 fecha_regreso date not null check(fecha_regreso>=fecha_salida),
 precio_centavos integer not null check(precio_centavos between 100 and 100000000),
 capacidad integer not null check(capacidad between 1 and 1000),
 estado_plan text not null check(estado_plan in ('abierta','cerrada')),
 revision integer not null,
 publicado_por uuid not null,
 publicado_en timestamptz not null default now(),
 unique(experiencia_id,fecha_salida)
);
alter table public.hila_catalogo_publicaciones_qa enable row level security;
revoke all on public.hila_catalogo_publicaciones_qa from public,anon,authenticated,service_role;

create or replace function public.hila_manager_publicaciones_qa()
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 perform public.hila_manager_autorizar_qa();
 return jsonb_build_object('ok',true,'ambiente','prueba','publicaciones',
  (select coalesce(jsonb_agg(jsonb_build_object('plan_id',p.plan_id,'revision',p.revision,'estado_plan',p.estado_plan,'publicado_en',p.publicado_en) order by p.publicado_en desc),'[]'::jsonb) from public.hila_catalogo_publicaciones_qa p));
end $$;
revoke all on function public.hila_manager_publicaciones_qa() from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_publicaciones_qa() to authenticated;

create or replace function public.hila_manager_publicar_plan_qa(p_id uuid,p_revision integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid; plan public.hila_plan_salidas_qa%rowtype; anterior public.hila_catalogo_publicaciones_qa%rowtype; nuevo public.hila_catalogo_publicaciones_qa%rowtype; sold bigint:=0;
begin
 u:=public.hila_manager_autorizar_qa();
 select * into plan from public.hila_plan_salidas_qa where id=p_id for update;
 if not found or plan.revision is distinct from p_revision then return jsonb_build_object('ok',false,'ambiente','prueba','error','El borrador cambió. Actualiza las experiencias.'); end if;
 if plan.estado_plan='abierta' and plan.fecha_salida<(clock_timestamp() at time zone 'America/Mexico_City')::date then return jsonb_build_object('ok',false,'ambiente','prueba','error','No se puede abrir una fecha pasada.'); end if;
 if plan.salida_base_id is not null then
  select coalesce(sum(d.cantidad),0) into sold from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=plan.salida_base_id and r.es_prueba and r.estado='pagada';
  if sold>plan.capacidad then return jsonb_build_object('ok',false,'ambiente','prueba','error','El cupo es inferior a los lugares reservados en QA.'); end if;
  if sold>0 and exists(select 1 from public.salidas s where s.id=plan.salida_base_id and (s.fecha_salida<>plan.fecha_salida or s.fecha_regreso<>plan.fecha_regreso)) then return jsonb_build_object('ok',false,'ambiente','prueba','error','La salida ya tiene reservas QA. Programa una fecha nueva para no mover a los participantes.'); end if;
 end if;
 if exists(select 1 from public.hila_catalogo_publicaciones_qa p where p.experiencia_id=plan.experiencia_id and p.fecha_salida=plan.fecha_salida and p.plan_id<>plan.id)
 or exists(select 1 from public.salidas s where s.experiencia_id=plan.experiencia_id and s.fecha_salida=plan.fecha_salida and s.id is distinct from plan.salida_base_id) then return jsonb_build_object('ok',false,'ambiente','prueba','error','La fecha ya existe en el catálogo QA.'); end if;
 select * into anterior from public.hila_catalogo_publicaciones_qa where plan_id=plan.id;
 if found and anterior.revision=plan.revision then return jsonb_build_object('ok',true,'ambiente','prueba','revision',plan.revision,'reintento',true); end if;
 insert into public.hila_catalogo_publicaciones_qa(plan_id,salida_base_id,experiencia_id,fecha_salida,fecha_regreso,precio_centavos,capacidad,estado_plan,revision,publicado_por)
 values(plan.id,plan.salida_base_id,plan.experiencia_id,plan.fecha_salida,plan.fecha_regreso,plan.precio_centavos,plan.capacidad,plan.estado_plan,plan.revision,u)
 on conflict(plan_id) do update set fecha_salida=excluded.fecha_salida,fecha_regreso=excluded.fecha_regreso,precio_centavos=excluded.precio_centavos,capacidad=excluded.capacidad,estado_plan=excluded.estado_plan,revision=excluded.revision,publicado_por=u,publicado_en=clock_timestamp()
 returning * into nuevo;
 insert into public.hila_plan_auditoria_qa(plan_id,usuario_id,cambio) values(plan.id,u,jsonb_build_object('accion','publicar_qa','anterior',to_jsonb(anterior),'nuevo',to_jsonb(nuevo)));
 return jsonb_build_object('ok',true,'ambiente','prueba','revision',nuevo.revision);
end $$;
revoke all on function public.hila_manager_publicar_plan_qa(uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_publicar_plan_qa(uuid,integer) to authenticated;

-- Vista lógica pública limitada: no devuelve identificadores de reservas, pagos ni personas.
create or replace function public.hila_catalogo_datos_qa()
returns table(salida_id uuid,experiencia_id text,nombre text,ubicacion text,fecha_salida date,fecha_regreso date,precio_centavos integer,capacidad integer,reservados bigint,disponibles bigint,origen text)
language plpgsql stable security definer set search_path='' as $$
begin
 if exists(select 1 from public.salidas s where s.venta_habilitada) or exists(select 1 from public.reservas r where not r.es_prueba) then raise exception 'Catálogo QA deshabilitado'; end if;
 return query
 with catalogo as (
 select s.id as id,s.id as base,s.experiencia_id,s.fecha_salida,s.fecha_regreso,e.precio_centavos,s.capacidad,'base_qa'::text as origen
 from public.salidas s join public.experiencias e on e.id=s.experiencia_id
 where not exists(select 1 from public.hila_catalogo_publicaciones_qa p where p.salida_base_id=s.id)
 union all
 select p.plan_id,p.salida_base_id,p.experiencia_id,p.fecha_salida,p.fecha_regreso,p.precio_centavos,p.capacidad,'publicacion_qa'::text from public.hila_catalogo_publicaciones_qa p where p.estado_plan='abierta'
 )
 select c.id,c.experiencia_id,e.nombre,e.ubicacion,c.fecha_salida,c.fecha_regreso,c.precio_centavos,c.capacidad,
 coalesce(o.n,0)::bigint,greatest(0,c.capacidad::bigint-coalesce(o.n,0)),c.origen
 from catalogo c join public.experiencias e on e.id=c.experiencia_id
 left join lateral (select sum(d.cantidad)::bigint as n from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=c.base and r.es_prueba and r.estado='pagada') o on true
 where c.fecha_salida>=(now() at time zone 'America/Mexico_City')::date;
end $$;
revoke all on function public.hila_catalogo_datos_qa() from public,anon,authenticated,service_role;

create or replace function public.hila_catalogo_dinamico_qa()
returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('ok',true,'ambiente','prueba','pago_habilitado',false,'salidas',coalesce(jsonb_agg(to_jsonb(c) order by c.fecha_salida,c.experiencia_id),'[]'::jsonb)) from public.hila_catalogo_datos_qa() c;
$$;
revoke all on function public.hila_catalogo_dinamico_qa() from public,anon,authenticated,service_role;
grant execute on function public.hila_catalogo_dinamico_qa() to anon,authenticated;

create or replace function public.hila_cotizar_dinamico_qa(p_salidas uuid[],p_cantidad integer)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare n integer; matches integer; distintos integer; subtotal bigint; pct integer; dto bigint; available boolean; lineas jsonb;
begin
 n:=cardinality(p_salidas);
 if n is null or n not between 1 and 4 or p_cantidad is null or p_cantidad not between 1 and 6 or array_position(p_salidas,null::uuid) is not null
 or (select count(distinct x) from unnest(p_salidas) u(x))<>n then return jsonb_build_object('ok',false,'ambiente','prueba','error','Selecciona de una a cuatro salidas y de una a seis personas.'); end if;
 select count(*),count(distinct c.experiencia_id),coalesce(sum(c.precio_centavos::bigint*p_cantidad),0),coalesce(bool_and(c.disponibles>=p_cantidad),false),coalesce(jsonb_agg(to_jsonb(c) order by c.fecha_salida,c.experiencia_id),'[]'::jsonb)
 into matches,distintos,subtotal,available,lineas from public.hila_catalogo_datos_qa() c where c.salida_id=any(p_salidas);
 if matches<>n or distintos<>n or not available then return jsonb_build_object('ok',false,'ambiente','prueba','error','La selección cambió, se repite una experiencia o no hay cupo suficiente. Actualiza el catálogo.'); end if;
 pct:=case n when 2 then 5 when 3 then 8 when 4 then 10 else 0 end;
 dto:=round(subtotal::numeric*pct/100)::bigint;
 return jsonb_build_object('ok',true,'ambiente','prueba','pago_habilitado',false,'cantidad',p_cantidad,'moneda','MXN','subtotal_centavos',subtotal,'descuento_pct',pct,'descuento_centavos',dto,'total_centavos',subtotal-dto,'salidas',lineas,'nota','Cotización de prueba. No reserva inventario ni genera una orden.');
end $$;
revoke all on function public.hila_cotizar_dinamico_qa(uuid[],integer) from public,anon,authenticated,service_role;
grant execute on function public.hila_cotizar_dinamico_qa(uuid[],integer) to anon,authenticated;
do $$ begin
 if has_function_privilege('anon','public.hila_manager_publicar_plan_qa(uuid,integer)','EXECUTE')
 or has_table_privilege('anon','public.hila_catalogo_publicaciones_qa','SELECT,INSERT,UPDATE,DELETE')
 or has_table_privilege('authenticated','public.hila_catalogo_publicaciones_qa','SELECT,INSERT,UPDATE,DELETE')
 then raise exception 'Permisos inesperados'; end if;
 if public.hila_catalogo_dinamico_qa()->>'pago_habilitado' is distinct from 'false' then raise exception 'Pago debe permanecer apagado'; end if;
 if public.hila_cotizar_dinamico_qa(array[]::uuid[],1)->>'ok' is distinct from 'false' then raise exception 'Validación de cotización incorrecta'; end if;
end $$;
commit;
select 'Catálogo dinámico QA instalado. Sin órdenes ni ventas habilitadas.' as resultado;
