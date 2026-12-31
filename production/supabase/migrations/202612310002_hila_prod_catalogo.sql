-- HILA PROD 002: catálogo, cotización y administración de salidas.
-- No crea reservas, no abre ventas, no despliega pagos ni copia fechas QA.
begin;

do $preflight$
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and not ventas_habilitadas)
 or exists(select 1 from public.reservas) or exists(select 1 from public.salidas)
 or exists(select 1 from public.experiencias) then
  raise exception 'Instalar únicamente en Hila-prod después de 001 y antes de cargar salidas';
 end if;
end $preflight$;

-- Catálogo inicial: nombres y precios del código aprobado. Las fechas,
-- precios específicos y capacidades deberán aprobarse antes de publicar.
insert into public.experiencias(id,nombre,ubicacion,pagina,precio_centavos) values
 ('vf','Hike + vía ferrata','Mineral del Chico, Hidalgo','via-ferrata.html',580000),
 ('col','Nevado de Colima','Jalisco','nevado-de-colima.html',510000),
 ('rap','Rapel en Corral de Piedra','Amanalco, Edomex','rapel-corral-de-piedra.html',430000),
 ('kay','Kayak al amanecer','Xochimilco, CDMX','kayak-xochimilco.html',100000);

alter table public.salidas
 add column precio_centavos integer not null check(precio_centavos between 100 and 100000000),
 add column estado_publicacion text not null default 'cerrada' check(estado_publicacion in ('abierta','cerrada')),
 add column revision_publicada integer not null default 1 check(revision_publicada>=1);

-- Lista de administradores separada de Supabase Auth. Crear usuarios
-- autenticados no concede acceso al Manager automáticamente.
create table public.hila_manager_usuarios (
 usuario_id uuid primary key references auth.users(id) on delete cascade,
 activo boolean not null default false,
 creado_en timestamptz not null default now()
);

create table public.hila_plan_salidas (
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

create table public.hila_plan_auditoria (
 id bigint generated always as identity primary key,
 plan_id uuid not null references public.hila_plan_salidas(id),
 usuario_id uuid not null,
 cambio jsonb not null,
 creado_en timestamptz not null default now()
);

-- Asignación individual por participante: base para cancelaciones parciales
-- y recuperación exacta de lugares. Se poblará únicamente al confirmar pago.
create table public.hila_lugares (
 reserva_id uuid not null,
 salida_id uuid not null,
 numero integer not null,
 estado text not null default 'activo' check(estado in ('activo','cancelado')),
 cancelado_en timestamptz,
 primary key(reserva_id,salida_id,numero),
 foreign key(reserva_id,salida_id) references public.detalle_reserva(reserva_id,salida_id),
 foreign key(reserva_id,numero) references public.participantes(reserva_id,numero),
 check((estado='cancelado')=(cancelado_en is not null))
);
create index hila_lugares_salida_idx on public.hila_lugares(salida_id,estado);

do $tablas$
declare t text;
begin
 foreach t in array array['hila_manager_usuarios','hila_plan_salidas','hila_plan_auditoria','hila_lugares']
 loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on table public.%I from public,anon,authenticated,service_role',t);
 end loop;
end $tablas$;
revoke all on sequence public.hila_plan_auditoria_id_seq from public,anon,authenticated,service_role;

create function public.hila_manager_autorizar()
returns uuid language plpgsql stable security definer set search_path='' as $fn$
declare u uuid;
begin
 u:=auth.uid();
 if u is null or not exists(select 1 from public.hila_manager_usuarios m where m.usuario_id=u and m.activo) then
  raise exception 'Acceso de administración no autorizado' using errcode='42501';
 end if;
 return u;
end $fn$;

-- Cupo conservador: de cada reserva pagada se cuentan los lugares no
-- cancelados; si faltan asignaciones, se conserva el cupo no asignado.
-- Pendientes se mantienen completos hasta conciliación expresa; nunca se
-- vende un asiento solo porque pasó un reloj mientras hay un pago incierto.
create function public.hila_ocupacion(p_salida uuid)
returns bigint language sql stable security definer set search_path='' as $fn$
 select coalesce(sum(case when r.estado='pendiente' then d.cantidad::bigint
 else greatest(0,d.cantidad::bigint-(select count(*) from public.hila_lugares l where l.reserva_id=d.reserva_id and l.salida_id=d.salida_id and l.estado='cancelado')) end),0)::bigint
 from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id
 where d.salida_id=p_salida and r.estado in ('pagada','pendiente');
$fn$;

create function public.hila_catalogo_datos()
returns table(salida_id uuid,experiencia_id text,nombre text,ubicacion text,fecha_salida date,fecha_regreso date,precio_centavos integer,capacidad integer,reservados bigint,disponibles bigint,origen text)
language sql stable security definer set search_path='' as $fn$
 select s.id,s.experiencia_id,e.nombre,e.ubicacion,s.fecha_salida,s.fecha_regreso,s.precio_centavos,s.capacidad,
 o.n,greatest(0,s.capacidad::bigint-o.n),'publicacion'::text
 from public.salidas s join public.experiencias e on e.id=s.experiencia_id
 cross join lateral (select public.hila_ocupacion(s.id) as n) o
 where s.estado_publicacion='abierta' and s.fecha_salida>=(now() at time zone 'America/Mexico_City')::date;
$fn$;

create function public.hila_catalogo_dinamico()
returns jsonb language sql stable security definer set search_path='' as $fn$
 select jsonb_build_object('ok',true,'ambiente','produccion','pago_habilitado',false,
 'salidas',coalesce(jsonb_agg(to_jsonb(c) order by c.fecha_salida,c.experiencia_id),'[]'::jsonb))
 from public.hila_catalogo_datos() c;
$fn$;

create function public.hila_cotizar_dinamico(p_salidas uuid[],p_cantidad integer)
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare n integer; coincidencias integer; distintos integer; subtotal bigint; pct integer; dto bigint; disponible boolean; lineas jsonb;
begin
 n:=cardinality(p_salidas);
 if n is null or n not between 1 and 4 or p_cantidad is null or p_cantidad not between 1 and 6
 or array_position(p_salidas,null::uuid) is not null
 or (select count(distinct x) from unnest(p_salidas) u(x))<>n then
  return jsonb_build_object('ok',false,'ambiente','produccion','error','Selección inválida.');
 end if;
 select count(*),count(distinct c.experiencia_id),coalesce(sum(c.precio_centavos::bigint*p_cantidad),0),
 coalesce(bool_and(c.disponibles>=p_cantidad),false),coalesce(jsonb_agg(to_jsonb(c) order by c.fecha_salida,c.experiencia_id),'[]'::jsonb)
 into coincidencias,distintos,subtotal,disponible,lineas from public.hila_catalogo_datos() c where c.salida_id=any(p_salidas);
 if coincidencias<>n or distintos<>n or not disponible or subtotal>2147483647 then
  return jsonb_build_object('ok',false,'ambiente','produccion','error','Selección no disponible. Actualiza el catálogo.');
 end if;
 pct:=case n when 2 then 5 when 3 then 8 when 4 then 10 else 0 end;
 dto:=round(subtotal::numeric*pct/100)::bigint;
 return jsonb_build_object('ok',true,'ambiente','produccion','pago_habilitado',false,'cantidad',p_cantidad,
 'moneda','MXN','subtotal_centavos',subtotal,'descuento_pct',pct,'descuento_centavos',dto,'total_centavos',subtotal-dto,'salidas',lineas);
end $fn$;

create function public.hila_manager_experiencias()
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare catalogo jsonb; salidas jsonb; planes jsonb;
begin
 perform public.hila_manager_autorizar();
 select coalesce(jsonb_agg(jsonb_build_object('id',e.id,'nombre',e.nombre,'ubicacion',e.ubicacion,'precio_centavos',e.precio_centavos) order by e.nombre),'[]'::jsonb) into catalogo from public.experiencias e;
 select coalesce(jsonb_agg(to_jsonb(s)||jsonb_build_object('reservados',public.hila_ocupacion(s.id)) order by s.fecha_salida,s.id),'[]'::jsonb) into salidas from public.salidas s;
 select coalesce(jsonb_agg(to_jsonb(p)-'creado_por'-'actualizado_por' order by p.fecha_salida,p.id),'[]'::jsonb) into planes from public.hila_plan_salidas p;
 return jsonb_build_object('ok',true,'ambiente','produccion','catalogo',catalogo,'salidas',salidas,'planes',planes);
end $fn$;

create function public.hila_manager_guardar_salida(p_id uuid,p_revision integer,p_salida_base_id uuid,p_experiencia_id text,p_fecha_salida date,p_fecha_regreso date,p_precio_centavos integer,p_capacidad integer,p_estado_plan text)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare u uuid; anterior public.hila_plan_salidas%rowtype; nuevo public.hila_plan_salidas%rowtype;
begin
 u:=public.hila_manager_autorizar();
 if p_revision is null or p_revision<0 or p_fecha_salida is null or p_fecha_regreso is null
 or p_fecha_salida<(clock_timestamp() at time zone 'America/Mexico_City')::date or p_fecha_regreso<p_fecha_salida or p_fecha_regreso>'2100-12-31'::date
 or p_precio_centavos is null or p_precio_centavos not between 100 and 100000000 or p_capacidad is null or p_capacidad not between 1 and 1000
 or p_estado_plan is null or p_estado_plan not in ('abierta','cerrada')
 or not exists(select 1 from public.experiencias where id=p_experiencia_id) then
  return jsonb_build_object('ok',false,'error','Revisa fechas, precio y cupo.');
 end if;
 if p_salida_base_id is not null and not exists(select 1 from public.salidas where id=p_salida_base_id and experiencia_id=p_experiencia_id) then
  return jsonb_build_object('ok',false,'error','Salida original inválida.');
 end if;
 if p_id is null then
  if p_revision<>0 then return jsonb_build_object('ok',false,'error','Revisión inválida.'); end if;
  insert into public.hila_plan_salidas(salida_base_id,experiencia_id,fecha_salida,fecha_regreso,precio_centavos,capacidad,estado_plan,creado_por,actualizado_por)
  values(p_salida_base_id,p_experiencia_id,p_fecha_salida,p_fecha_regreso,p_precio_centavos,p_capacidad,p_estado_plan,u,u) returning * into nuevo;
 else
  select * into anterior from public.hila_plan_salidas where id=p_id for update;
  if not found or anterior.revision<>p_revision or anterior.salida_base_id is distinct from p_salida_base_id or anterior.experiencia_id<>p_experiencia_id then
   return jsonb_build_object('ok',false,'error','El borrador cambió. Actualiza.');
  end if;
  update public.hila_plan_salidas set fecha_salida=p_fecha_salida,fecha_regreso=p_fecha_regreso,precio_centavos=p_precio_centavos,capacidad=p_capacidad,estado_plan=p_estado_plan,revision=revision+1,actualizado_por=u,actualizado_en=clock_timestamp() where id=p_id returning * into nuevo;
 end if;
 insert into public.hila_plan_auditoria(plan_id,usuario_id,cambio) values(nuevo.id,u,jsonb_build_object('accion','guardar','anterior',case when p_id is null then null else to_jsonb(anterior) end,'nuevo',to_jsonb(nuevo)));
 return jsonb_build_object('ok',true,'ambiente','produccion','plan_id',nuevo.id,'revision',nuevo.revision);
exception when unique_violation then return jsonb_build_object('ok',false,'error','Ya existe un borrador para esa fecha o salida.');
end $fn$;

create function public.hila_manager_publicar_plan(p_id uuid,p_revision integer)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare u uuid; p public.hila_plan_salidas%rowtype; a public.salidas%rowtype; n public.salidas%rowtype; sid uuid;
begin
 u:=public.hila_manager_autorizar();
 -- Durante esta fase solo se admite publicar catálogo con ventas globales cerradas.
 -- El checkout futuro deberá compartir el bloqueo de inventario.
 if not exists(select 1 from public.hila_configuracion where id and not ventas_habilitadas) then
  raise exception 'Publicación bloqueada hasta instalar gestión de inventario comercial';
 end if;
 select * into p from public.hila_plan_salidas where id=p_id for update;
 if not found or p.revision is distinct from p_revision then return jsonb_build_object('ok',false,'error','El borrador cambió.'); end if;
 if p.estado_plan='abierta' and p.fecha_salida<(clock_timestamp() at time zone 'America/Mexico_City')::date then
  return jsonb_build_object('ok',false,'error','No se puede publicar una fecha pasada.');
 end if;
 sid:=coalesce(p.salida_base_id,p.id);
 select * into a from public.salidas where id=sid for update;
 if found and a.revision_publicada=p.revision and a.fecha_salida=p.fecha_salida and a.fecha_regreso=p.fecha_regreso
 and a.precio_centavos=p.precio_centavos and a.capacidad=p.capacidad and a.estado_publicacion=p.estado_plan then
  return jsonb_build_object('ok',true,'ambiente','produccion','revision',p.revision,'reintento',true);
 end if;
 if exists(select 1 from public.detalle_reserva where salida_id=sid) then
  return jsonb_build_object('ok',false,'error','Hay reservas asociadas; no se modifica una salida con historial en esta fase.');
 end if;
 insert into public.salidas(id,experiencia_id,fecha_salida,fecha_regreso,precio_centavos,capacidad,estado_publicacion,revision_publicada,venta_habilitada)
 values(sid,p.experiencia_id,p.fecha_salida,p.fecha_regreso,p.precio_centavos,p.capacidad,p.estado_plan,p.revision,false)
 on conflict(id) do update set fecha_salida=excluded.fecha_salida,fecha_regreso=excluded.fecha_regreso,precio_centavos=excluded.precio_centavos,capacidad=excluded.capacidad,estado_publicacion=excluded.estado_publicacion,revision_publicada=excluded.revision_publicada,venta_habilitada=false returning * into n;
 insert into public.hila_plan_auditoria(plan_id,usuario_id,cambio) values(p.id,u,jsonb_build_object('accion','publicar','anterior',to_jsonb(a),'nuevo',to_jsonb(n)));
 return jsonb_build_object('ok',true,'ambiente','produccion','revision',p.revision,'salida_id',sid);
exception when unique_violation then return jsonb_build_object('ok',false,'error','Ya existe una salida en esa fecha.');
end $fn$;

revoke all on function public.hila_manager_autorizar(),public.hila_ocupacion(uuid),public.hila_catalogo_datos(),
 public.hila_catalogo_dinamico(),public.hila_cotizar_dinamico(uuid[],integer),
 public.hila_manager_experiencias(),public.hila_manager_guardar_salida(uuid,integer,uuid,text,date,date,integer,integer,text),
 public.hila_manager_publicar_plan(uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.hila_catalogo_dinamico(),public.hila_cotizar_dinamico(uuid[],integer) to anon,authenticated;
grant execute on function public.hila_manager_experiencias(),public.hila_manager_guardar_salida(uuid,integer,uuid,text,date,date,integer,integer,text),
 public.hila_manager_publicar_plan(uuid,integer) to authenticated;

-- Regresión transaccional: los datos auxiliares nunca se conservan.
do $prueba$
declare v uuid; c uuid; r uuid; k uuid; q jsonb; fecha date:=(now() at time zone 'America/Mexico_City')::date+60;
begin
 if public.hila_catalogo_dinamico()->>'pago_habilitado' is distinct from 'false'
 or public.hila_cotizar_dinamico(array[]::uuid[],1)->>'ok' is distinct from 'false' then raise exception 'Catálogo inválido'; end if;
 begin
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,precio_centavos,capacidad,estado_publicacion) values('vf',fecha,fecha,580000,2,'abierta') returning id into v;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,precio_centavos,capacidad,estado_publicacion) values('col',fecha+1,fecha+1,510000,2,'abierta') returning id into c;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,precio_centavos,capacidad,estado_publicacion) values('rap',fecha+2,fecha+2,430000,2,'abierta') returning id into r;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,precio_centavos,capacidad,estado_publicacion) values('kay',fecha+3,fecha+3,100000,2,'abierta') returning id into k;
  q:=public.hila_cotizar_dinamico(array[v],1);
  if q->>'total_centavos' is distinct from '580000' then raise exception 'Error precio individual'; end if;
  q:=public.hila_cotizar_dinamico(array[v,c],2);
  if q->>'total_centavos' is distinct from '2071000' or q->>'descuento_pct' is distinct from '5' then raise exception 'Error paquete 2'; end if;
  q:=public.hila_cotizar_dinamico(array[v,c,r],1);
  if q->>'total_centavos' is distinct from '1398400' or q->>'descuento_pct' is distinct from '8' then raise exception 'Error paquete 3'; end if;
  q:=public.hila_cotizar_dinamico(array[v,c,r,k],1);
  if q->>'total_centavos' is distinct from '1458000' or q->>'descuento_pct' is distinct from '10' then raise exception 'Error paquete 4'; end if;
  if public.hila_cotizar_dinamico(array[v,v],1)->>'ok' is distinct from 'false'
  or public.hila_cotizar_dinamico(array[v,c],3)->>'ok' is distinct from 'false' then raise exception 'Error duplicidad o cupo'; end if;
  raise exception using errcode='ZX001',message=' revertir datos auxiliares ';
 exception when sqlstate 'ZX001' then null;
 end;
 if exists(select 1 from public.salidas) or exists(select 1 from public.reservas)
 or exists(select 1 from public.hila_manager_usuarios)
 or has_function_privilege('anon','public.hila_manager_experiencias()','EXECUTE')
 or has_function_privilege('anon','public.hila_manager_publicar_plan(uuid,integer)','EXECUTE')
 or has_table_privilege('authenticated','public.hila_lugares','SELECT,INSERT,UPDATE,DELETE')
 or has_table_privilege('authenticated','public.hila_manager_usuarios','SELECT,INSERT,UPDATE,DELETE')
 then raise exception 'Aislamiento de producción inválido'; end if;
end $prueba$;

commit;
select 'HILA PROD: catálogo y precios instalados; ventas cerradas' as resultado,
 (select count(*) from public.experiencias) as experiencias,
 (select count(*) from public.salidas) as salidas,
 (select count(*) from public.reservas) as reservas,
 (select ventas_habilitadas from public.hila_configuracion where id) as ventas_habilitadas;
