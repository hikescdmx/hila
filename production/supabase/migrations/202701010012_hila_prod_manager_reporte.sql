-- HILA PROD 012: reporte masivo de operación y fichas privadas.
-- Solo lecturas de reservas; audita exportaciones. No cambia pagos, ventas ni permisos.
begin;
do $preflight$
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion')
 or to_regprocedure('public.hila_manager_ficha_prod(uuid,text)') is null
 then raise exception 'Instalar 012 solo en Hila-prod despues de 011'; end if;
end $preflight$;

create table if not exists public.hila_reportes_auditoria (
 id bigint generated always as identity primary key,
 usuario_id uuid not null,
 filtros jsonb not null,
 incluye_fichas boolean not null,
 participantes integer not null,
 lugares integer not null,
 fichas integer not null,
 creado_en timestamptz not null default now()
);
alter table public.hila_reportes_auditoria enable row level security;
revoke all on table public.hila_reportes_auditoria from public,anon,authenticated,service_role;
revoke all on sequence public.hila_reportes_auditoria_id_seq from public,anon,authenticated,service_role;

create or replace function public.hila_manager_reporte_prod(p_experiencia text,p_desde date,p_hasta date,p_estado text,p_incluir_fichas boolean)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare u uuid; posiciones jsonb; personas jsonb; salidas jsonb; fichas jsonb:='[]'::jsonb; x jsonb; f jsonb; pid uuid; filtros jsonb;
begin
 u:=public.hila_manager_autorizar();
 if p_estado is null or p_estado not in ('todos','completos','pendientes') or p_incluir_fichas is null
 or (p_desde is not null and p_hasta is not null and p_desde>p_hasta)
 or (p_experiencia is not null and not exists(select 1 from public.experiencias where id=p_experiencia))
 then return jsonb_build_object('ok',false,'error','Filtros inválidos.'); end if;
 if p_incluir_fichas and not exists(select 1 from public.hila_manager_usuarios where usuario_id=u and activo and fichas_autorizadas)
 then return jsonb_build_object('ok',false,'error','Tu cuenta no está autorizada para exportar fichas de salud.'); end if;
 filtros:=jsonb_build_object('experiencia',p_experiencia,'desde',p_desde,'hasta',p_hasta,'estado',p_estado);
 with posiciones_filtradas as materialized (
  select p.id as participante_id,p.numero,p.estado as registro,
   case when p.estado='completado' then nullif(btrim(concat_ws(' ',p.nombre,p.apellido)),'') else null end as nombre,
   r.id as reserva_id,r.nombre_comprador as organizador,r.pagada_en as fecha_compra,
   (select i.orden_id from public.hila_checkout_intentos i where i.reserva_id=r.id and i.estado='confirmado' limit 1) as orden_id,
   s.id as salida_id,e.id as experiencia_id,e.nombre as experiencia,s.fecha_salida,s.fecha_regreso,s.capacidad
  from public.hila_lugares l
  join public.reservas r on r.id=l.reserva_id and r.estado='pagada'
  join public.participantes p on p.reserva_id=r.id and p.numero=l.numero and p.estado in ('pendiente','completado')
  join public.salidas s on s.id=l.salida_id
  join public.experiencias e on e.id=s.experiencia_id
  where l.estado='activo' and (p_experiencia is null or e.id=p_experiencia)
   and (p_desde is null or s.fecha_salida>=p_desde) and (p_hasta is null or s.fecha_salida<=p_hasta)
   and (p_estado='todos' or (p_estado='completos' and p.estado='completado') or (p_estado='pendientes' and p.estado='pendiente'))
  order by s.fecha_salida,e.nombre,s.id,r.id,p.numero
  limit 2001
 ), directorio as (
  select distinct participante_id,numero,registro,nombre,reserva_id,organizador,fecha_compra,orden_id from posiciones_filtradas
 ), fechas as (
  select salida_id,experiencia_id,experiencia,fecha_salida,fecha_regreso,capacidad,
   count(*) as incluidos,count(*) filter(where registro='completado') as completos
  from posiciones_filtradas group by salida_id,experiencia_id,experiencia,fecha_salida,fecha_regreso,capacidad
 )
 select
  coalesce((select jsonb_agg(to_jsonb(q) order by q.fecha_salida,q.experiencia,q.salida_id,q.reserva_id,q.numero) from posiciones_filtradas q),'[]'::jsonb),
  coalesce((select jsonb_agg(to_jsonb(d) order by d.fecha_compra,d.reserva_id,d.numero) from directorio d),'[]'::jsonb),
  coalesce((select jsonb_agg(to_jsonb(z)||jsonb_build_object('ocupados',(select count(*) from public.hila_lugares l join public.reservas r on r.id=l.reserva_id and r.estado='pagada' where l.salida_id=z.salida_id and l.estado='activo')) order by z.fecha_salida,z.experiencia,z.salida_id) from fechas z),'[]'::jsonb)
 into posiciones,personas,salidas;
 if jsonb_array_length(posiciones)>2000 or jsonb_array_length(personas)>500 then
  return jsonb_build_object('ok',false,'error','El reporte supera 500 participantes o 2000 lugares. Selecciona una experiencia o un intervalo de fechas más pequeño.');
 end if;
 if p_incluir_fichas then
  for x in select value from jsonb_array_elements(personas) where value->>'registro'='completado' loop
   pid:=(x->>'participante_id')::uuid;
   if public.hila_manager_ficha_disponible_prod(pid,u) then
    f:=public.hila_manager_ficha_prod(pid,'exportar');
    if f->>'ok' is distinct from 'true' then return jsonb_build_object('ok',false,'error','No se pudo confirmar la autorización de todas las fichas.'); end if;
    fichas:=fichas||jsonb_build_array(jsonb_build_object('participante_id',pid,'ficha',f->'ficha'));
   end if;
  end loop;
 end if;
 insert into public.hila_reportes_auditoria(usuario_id,filtros,incluye_fichas,participantes,lugares,fichas)
 values(u,filtros,p_incluir_fichas,jsonb_array_length(personas),jsonb_array_length(posiciones),jsonb_array_length(fichas));
 return jsonb_build_object('ok',true,'ambiente','produccion','filtros',filtros,'generado_en',clock_timestamp(),'incluye_fichas',p_incluir_fichas,
 'lugares',posiciones,'participantes',personas,'salidas',salidas,'fichas',fichas);
end $fn$;
revoke all on function public.hila_manager_reporte_prod(text,date,date,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_reporte_prod(text,date,date,text,boolean) to authenticated;
do $regresion$
begin
 if has_function_privilege('anon','public.hila_manager_reporte_prod(text,date,date,text,boolean)','EXECUTE')
 or has_function_privilege('service_role','public.hila_manager_reporte_prod(text,date,date,text,boolean)','EXECUTE')
 or not has_function_privilege('authenticated','public.hila_manager_reporte_prod(text,date,date,text,boolean)','EXECUTE')
 or has_table_privilege('authenticated','public.hila_reportes_auditoria','SELECT,INSERT,UPDATE,DELETE')
 then raise exception 'Privilegios de reporte incorrectos'; end if;
end $regresion$;
commit;
select 'HILA PROD: reporte de participantes instalado' as resultado,
 (select count(*) from public.hila_reportes_auditoria) as reportes_auditados;
