-- HILA Manager: planificación administrativa QA. No modifica salidas, experiencias, pagos ni checkout.
begin;
select public.hila_checkout_qa_bloquear();
create table if not exists public.hila_plan_salidas_qa (
 id uuid primary key default gen_random_uuid(),
 salida_base_id uuid unique references public.salidas(id),
 experiencia_id text not null references public.experiencias(id),
 fecha_salida date not null,
 fecha_regreso date not null check(fecha_regreso>=fecha_salida),
 precio_centavos integer not null check(precio_centavos between 100 and 100000000),
 capacidad integer not null check(capacidad between 1 and 1000),
 estado_plan text not null check(estado_plan in ('abierta','cerrada')),
 revision integer not null default 1 check(revision>=1),
 creado_por uuid not null,
 actualizado_por uuid not null,
 actualizado_en timestamptz not null default now(),
 unique(experiencia_id,fecha_salida)
);
create table if not exists public.hila_plan_auditoria_qa (
 id bigint generated always as identity primary key,
 plan_id uuid not null references public.hila_plan_salidas_qa(id),
 usuario_id uuid not null,
 cambio jsonb not null,
 creado_en timestamptz not null default now()
);
alter table public.hila_plan_salidas_qa enable row level security;
alter table public.hila_plan_auditoria_qa enable row level security;
revoke all on public.hila_plan_salidas_qa,public.hila_plan_auditoria_qa from public,anon,authenticated,service_role;

create or replace function public.hila_manager_experiencias_qa()
returns jsonb language plpgsql security definer set search_path='' as $$
declare catalogo jsonb; salidas jsonb; planes jsonb;
begin
 perform public.hila_manager_autorizar_qa();
 select coalesce(jsonb_agg(jsonb_build_object('id',e.id,'nombre',e.nombre,'ubicacion',e.ubicacion,'precio_centavos',e.precio_centavos) order by e.nombre),'[]'::jsonb) into catalogo from public.experiencias e;
 select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'experiencia_id',s.experiencia_id,'fecha_salida',s.fecha_salida,'fecha_regreso',s.fecha_regreso,'precio_centavos',e.precio_centavos,'capacidad',s.capacidad,'venta_habilitada',s.venta_habilitada,'reservados',(select coalesce(sum(d.cantidad),0) from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=s.id and r.es_prueba and r.estado='pagada')) order by s.fecha_salida,s.id),'[]'::jsonb) into salidas from public.salidas s join public.experiencias e on e.id=s.experiencia_id;
 select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'salida_base_id',p.salida_base_id,'experiencia_id',p.experiencia_id,'fecha_salida',p.fecha_salida,'fecha_regreso',p.fecha_regreso,'precio_centavos',p.precio_centavos,'capacidad',p.capacidad,'estado_plan',p.estado_plan,'revision',p.revision,'actualizado_en',p.actualizado_en) order by p.fecha_salida,p.id),'[]'::jsonb) into planes from public.hila_plan_salidas_qa p;
 return jsonb_build_object('ok',true,'ambiente','prueba','catalogo',catalogo,'salidas',salidas,'planes',planes);
end $$;
revoke all on function public.hila_manager_experiencias_qa() from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_experiencias_qa() to authenticated;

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
  select coalesce(sum(d.cantidad),0) into reservados from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=p_salida_base_id and r.es_prueba and r.estado='pagada';
  if p_capacidad<reservados then return jsonb_build_object('ok',false,'ambiente','prueba','error','El cupo planificado no puede ser inferior a los lugares ya reservados en prueba.'); end if;
 end if;
 if exists(select 1 from public.salidas s where s.experiencia_id=p_experiencia_id and s.fecha_salida=p_fecha_salida and s.id is distinct from p_salida_base_id)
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
revoke all on function public.hila_manager_guardar_salida_qa(uuid,integer,uuid,text,date,date,integer,integer,text) from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_guardar_salida_qa(uuid,integer,uuid,text,date,date,integer,integer,text) to authenticated;
do $$ begin
 if has_function_privilege('anon','public.hila_manager_experiencias_qa()','EXECUTE')
 or has_function_privilege('anon','public.hila_manager_guardar_salida_qa(uuid,integer,uuid,text,date,date,integer,integer,text)','EXECUTE')
 or has_table_privilege('authenticated','public.hila_plan_salidas_qa','SELECT,INSERT,UPDATE,DELETE')
 or has_table_privilege('authenticated','public.hila_plan_auditoria_qa','SELECT,INSERT,UPDATE,DELETE')
 then raise exception 'Permisos inesperados'; end if;
 begin perform public.hila_manager_experiencias_qa(); raise exception 'Acceso sin usuario'; exception when insufficient_privilege then null; end;
end $$;
commit;
select 'Planificación de experiencias QA instalada. Checkout y ventas sin cambios.' as resultado;
