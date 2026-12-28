-- HILA-dev: laboratorio de apartados QA. No vincula orden ni crea pagos.
-- Solo publicaciones nuevas sin salida_base_id; las cuatro fechas del checkout histórico permanecen intactas.
begin;
select public.hila_checkout_qa_bloquear();
create table if not exists public.hila_apartados_qa (
 id uuid primary key,
 salidas uuid[] not null check(cardinality(salidas) between 1 and 4 and array_position(salidas,null::uuid) is null),
 cantidad integer not null check(cantidad between 1 and 6),
 cotizacion jsonb not null,
 creado_por uuid not null,
 creado_en timestamptz not null default clock_timestamp(),
 expira_en timestamptz not null,
 cancelado_en timestamptz,
 check(expira_en>creado_en)
);
alter table public.hila_apartados_qa enable row level security;
revoke all on public.hila_apartados_qa from public,anon,authenticated,service_role;
create index if not exists hila_apartados_qa_salidas_idx on public.hila_apartados_qa using gin(salidas);
create or replace function public.hila_manager_publicar_plan_qa(p_id uuid,p_revision integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid; plan public.hila_plan_salidas_qa%rowtype; anterior public.hila_catalogo_publicaciones_qa%rowtype; nuevo public.hila_catalogo_publicaciones_qa%rowtype; sold bigint:=0; apartados bigint:=0;
begin
 u:=public.hila_manager_autorizar_qa();
 perform public.hila_checkout_qa_bloquear();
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
 select coalesce(sum(a.cantidad),0) into apartados from public.hila_apartados_qa a where plan.id=any(a.salidas) and a.cancelado_en is null and a.expira_en>clock_timestamp();
 if apartados>0 and anterior.revision is distinct from plan.revision then return jsonb_build_object('ok',false,'ambiente','prueba','error','Hay apartados activos. Espera su vencimiento o libera los apartados de prueba antes de publicar cambios.'); end if;
 if anterior.revision=plan.revision then return jsonb_build_object('ok',true,'ambiente','prueba','revision',plan.revision,'reintento',true); end if;
 insert into public.hila_catalogo_publicaciones_qa(plan_id,salida_base_id,experiencia_id,fecha_salida,fecha_regreso,precio_centavos,capacidad,estado_plan,revision,publicado_por)
 values(plan.id,plan.salida_base_id,plan.experiencia_id,plan.fecha_salida,plan.fecha_regreso,plan.precio_centavos,plan.capacidad,plan.estado_plan,plan.revision,u)
 on conflict(plan_id) do update set fecha_salida=excluded.fecha_salida,fecha_regreso=excluded.fecha_regreso,precio_centavos=excluded.precio_centavos,capacidad=excluded.capacidad,estado_plan=excluded.estado_plan,revision=excluded.revision,publicado_por=u,publicado_en=clock_timestamp()
 returning * into nuevo;
 insert into public.hila_plan_auditoria_qa(plan_id,usuario_id,cambio) values(plan.id,u,jsonb_build_object('accion','publicar_qa','anterior',to_jsonb(anterior),'nuevo',to_jsonb(nuevo)));
 return jsonb_build_object('ok',true,'ambiente','prueba','revision',nuevo.revision);
end $$;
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
 coalesce(o.n,0)::bigint,greatest(0,c.capacidad::bigint-coalesce(o.n,0)-coalesce(a.n,0)),c.origen
 from catalogo c join public.experiencias e on e.id=c.experiencia_id
 left join lateral (select sum(d.cantidad)::bigint as n from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=c.base and r.es_prueba and r.estado='pagada') o on true
 left join lateral (select sum(x.cantidad)::bigint as n from public.hila_apartados_qa x where c.id=any(x.salidas) and x.cancelado_en is null and x.expira_en>statement_timestamp()) a on true
 where c.fecha_salida>=(now() at time zone 'America/Mexico_City')::date;
end $$;
-- Privado: una transacción serializa publicación, cotización y alta. Nunca se aceptan precios del navegador.
create or replace function public.hila_apartar_interno_qa(p_id uuid,p_salidas uuid[],p_cantidad integer,p_usuario uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare ids uuid[]; v public.hila_apartados_qa%rowtype; c jsonb;
begin
 if p_id is null or p_usuario is null or p_salidas is null or cardinality(p_salidas) not between 1 and 4 or array_position(p_salidas,null::uuid) is not null or p_cantidad is null or p_cantidad not between 1 and 6
 or (select count(distinct x) from unnest(p_salidas) u(x))<>cardinality(p_salidas) then return jsonb_build_object('ok',false,'ambiente','prueba','error','Selección inválida.'); end if;
 select array_agg(x order by x) into ids from unnest(p_salidas) u(x);
 perform public.hila_checkout_qa_bloquear();
 select * into v from public.hila_apartados_qa where id=p_id;
 if found then
  if v.salidas is distinct from ids or v.cantidad<>p_cantidad or v.creado_por<>p_usuario then return jsonb_build_object('ok',false,'ambiente','prueba','error','Identificador ya utilizado.'); end if;
  if v.cancelado_en is not null or v.expira_en<=clock_timestamp() then return jsonb_build_object('ok',false,'ambiente','prueba','error','El apartado terminó. Inicia otro.'); end if;
  return jsonb_build_object('ok',true,'ambiente','prueba','id',v.id,'expira_en',v.expira_en,'total_centavos',v.cotizacion->'total_centavos','reintento',true);
 end if;
 if (select count(*) from public.hila_catalogo_publicaciones_qa p where p.plan_id=any(ids) and p.salida_base_id is null and p.estado_plan='abierta')<>cardinality(ids) then return jsonb_build_object('ok',false,'ambiente','prueba','error','La prueba solo admite publicaciones nuevas abiertas.'); end if;
 c:=public.hila_cotizar_dinamico_qa(ids,p_cantidad);
 if c->>'ok' is distinct from 'true' then return c; end if;
 insert into public.hila_apartados_qa(id,salidas,cantidad,cotizacion,creado_por,expira_en) values(p_id,ids,p_cantidad,c,p_usuario,clock_timestamp()+interval '15 minutes') returning * into v;
 return jsonb_build_object('ok',true,'ambiente','prueba','id',v.id,'expira_en',v.expira_en,'total_centavos',c->'total_centavos','reintento',false);
end $$;
revoke all on function public.hila_apartar_interno_qa(uuid,uuid[],integer,uuid) from public,anon,authenticated,service_role;
create or replace function public.hila_manager_apartar_qa(p_id uuid,p_salidas uuid[],p_cantidad integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid;
begin
 u:=public.hila_manager_autorizar_qa();
 return public.hila_apartar_interno_qa(p_id,p_salidas,p_cantidad,u);
end $$;
create or replace function public.hila_manager_liberar_apartado_qa(p_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 perform public.hila_manager_autorizar_qa();
 perform public.hila_checkout_qa_bloquear();
 update public.hila_apartados_qa set cancelado_en=clock_timestamp() where id=p_id and cancelado_en is null and expira_en>clock_timestamp();
 return jsonb_build_object('ok',true,'ambiente','prueba');
end $$;
create or replace function public.hila_manager_apartados_qa()
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 perform public.hila_manager_autorizar_qa();
 return jsonb_build_object('ok',true,'ambiente','prueba','apartados',
  (select coalesce(jsonb_agg(jsonb_build_object('id',a.id,'salidas',a.salidas,'cantidad',a.cantidad,'expira_en',a.expira_en) order by a.expira_en),'[]'::jsonb) from public.hila_apartados_qa a where a.cancelado_en is null and a.expira_en>statement_timestamp()));
end $$;
do $$ declare f text; begin
 foreach f in array array['public.hila_manager_apartar_qa(uuid,uuid[],integer)','public.hila_manager_liberar_apartado_qa(uuid)','public.hila_manager_apartados_qa()'] loop
  execute 'revoke all on function '||f||' from public,anon,authenticated,service_role';
  execute 'grant execute on function '||f||' to authenticated';
  if has_function_privilege('anon',f,'EXECUTE') or not has_function_privilege('authenticated',f,'EXECUTE') then raise exception 'Permisos inesperados'; end if;
 end loop;
 if has_function_privilege('authenticated','public.hila_apartar_interno_qa(uuid,uuid[],integer,uuid)','EXECUTE') or has_table_privilege('authenticated','public.hila_apartados_qa','SELECT,INSERT,UPDATE,DELETE') or has_table_privilege('anon','public.hila_apartados_qa','SELECT,INSERT,UPDATE,DELETE') then raise exception 'Acceso directo no permitido'; end if;
 if public.hila_catalogo_dinamico_qa()->>'pago_habilitado' is distinct from 'false' then raise exception 'Pago debe permanecer apagado'; end if;
end $$;
-- Prueba transaccional con publicación ficticia; todo se revierte al salir del bloque.
do $$
declare pid uuid:=gen_random_uuid(); uid uuid:=gen_random_uuid(); hid uuid:=gen_random_uuid(); d date:='2099-11-19'; r jsonb; n bigint;
begin
 begin
  while exists(select 1 from public.hila_plan_salidas_qa where experiencia_id='vf' and fecha_salida=d) or exists(select 1 from public.salidas where experiencia_id='vf' and fecha_salida=d) loop d:=d+1; end loop;
  insert into public.hila_plan_salidas_qa(id,experiencia_id,fecha_salida,fecha_regreso,precio_centavos,capacidad,estado_plan,creado_por,actualizado_por) values(pid,'vf',d,d,590000,1,'abierta',uid,uid);
  insert into public.hila_catalogo_publicaciones_qa(plan_id,experiencia_id,fecha_salida,fecha_regreso,precio_centavos,capacidad,estado_plan,revision,publicado_por) values(pid,'vf',d,d,590000,1,'abierta',1,uid);
  r:=public.hila_apartar_interno_qa(hid,array[pid],1,uid);
  if r->>'ok' is distinct from 'true' or r->>'total_centavos' is distinct from '590000' then raise exception 'No se apartó el lugar'; end if;
  select disponibles into n from public.hila_catalogo_datos_qa() where salida_id=pid;
  if n is distinct from 0::bigint then raise exception 'No se descontó el apartado'; end if;
  if public.hila_apartar_interno_qa(gen_random_uuid(),array[pid],1,uid)->>'ok' is distinct from 'false' then raise exception 'Se permitió sobreventa'; end if;
  if public.hila_apartar_interno_qa(hid,array[pid],1,uid)->>'reintento' is distinct from 'true' then raise exception 'Reintento no idempotente'; end if;
  update public.hila_apartados_qa set cancelado_en=clock_timestamp() where id=hid;
  select disponibles into n from public.hila_catalogo_datos_qa() where salida_id=pid;
  if n is distinct from 1::bigint then raise exception 'No se liberó el lugar'; end if;
  hid:=gen_random_uuid();
  if public.hila_apartar_interno_qa(hid,array[pid],1,uid)->>'ok' is distinct from 'true' then raise exception 'No se pudo apartar otra vez'; end if;
  update public.hila_apartados_qa set creado_en=clock_timestamp()-interval '16 minutes',expira_en=clock_timestamp()-interval '1 minute' where id=hid;
  select disponibles into n from public.hila_catalogo_datos_qa() where salida_id=pid;
  if n is distinct from 1::bigint then raise exception 'No se liberó por vencimiento'; end if;
  raise sqlstate 'HA001' using message='Prueba revertida';
 exception when sqlstate 'HA001' then null; end;
end $$;
commit;
select 'Apartados QA instalados. Pruebas de cupo, reintento, liberación y vencimiento superadas. Sin pagos.' as resultado;
