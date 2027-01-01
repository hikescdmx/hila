-- HILA PROD 013 | Reembolso TOTAL, primero conciliado por Mercado Pago.
-- Instalación inactiva: no cancela ni mueve dinero.
begin;
do $preflight$
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion')
 or to_regprocedure('public.hila_manager_reporte_prod(text,date,date,text,boolean)') is null
 then raise exception 'Instalar exclusivamente en Hila-prod despues de 012'; end if;
end $preflight$;
alter table public.hila_configuracion add column if not exists reembolsos_habilitados boolean not null default false;
alter table public.hila_manager_usuarios add column if not exists reembolsos_autorizados boolean not null default false;
create table if not exists public.hila_reembolsos_prod(
 id uuid primary key default gen_random_uuid(),
 reserva_id uuid not null unique references public.reservas(id),
 operador_id uuid not null,
 orden_id text not null unique,
 pago_id text not null unique,
 referencia_externa text not null,
 importe_centavos integer not null check(importe_centavos>0),
 estado text not null default 'preparado' check(estado in ('preparado','solicitado','confirmado')),
 creado_en timestamptz not null default now(),
 solicitado_en timestamptz,
 aplicado_en timestamptz,
 referencia_reembolso text unique,
 check((estado='confirmado')=(aplicado_en is not null and referencia_reembolso is not null))
);
alter table public.hila_reembolsos_prod enable row level security;
revoke all on table public.hila_reembolsos_prod from public,anon,authenticated,service_role;

-- Only the authenticated Manager may authorize an exact, full amount.
create or replace function public.hila_manager_reembolso_prod(p_reserva_id uuid,p_importe_centavos integer,p_accion text)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare u uuid; r public.reservas%rowtype; i public.hila_checkout_intentos%rowtype; p public.pagos%rowtype; c public.hila_reembolsos_prod%rowtype;
begin
 u:=public.hila_manager_autorizar();
 if not exists(select 1 from public.hila_manager_usuarios where usuario_id=u and activo and reembolsos_autorizados) then raise exception 'Operador sin permiso de reembolso' using errcode='42501'; end if;
 if p_accion not in ('consultar','iniciar') or p_accion is null then raise exception 'Accion invalida'; end if;
 select * into r from public.reservas where id=p_reserva_id for update;
 if not found or r.estado not in ('pagada','reembolsada') or r.total_centavos is distinct from p_importe_centavos then
 return jsonb_build_object('ok',false,'error','La reserva o importe no coincide.'); end if;
 select * into c from public.hila_reembolsos_prod where reserva_id=r.id;
 if found then
 if p_accion='iniciar' and c.estado='preparado' and not exists(select 1 from public.hila_configuracion where id and reembolsos_habilitados)
 then return jsonb_build_object('ok',false,'error','Reembolsos cerrados.'); end if;
 return jsonb_build_object('ok',true,'ambiente','produccion','id',c.id,'estado',c.estado,'importe_centavos',c.importe_centavos,'referencia',c.referencia_reembolso);
 end if;
 if r.estado<>'pagada' or not exists(select 1 from public.hila_configuracion where id and reembolsos_habilitados)
 then return jsonb_build_object('ok',false,'error','Reembolsos no disponibles.'); end if;
 select * into i from public.hila_checkout_intentos where reserva_id=r.id and estado='confirmado';
 if not found then return jsonb_build_object('ok',false,'error','Orden no conciliada.'); end if;
 select * into p from public.pagos where reserva_id=r.id and estado='aprobado' and orden_proveedor=i.orden_id and monto_centavos=r.total_centavos and moneda='MXN' and verificado_en is not null;
 if not found or (select count(*) from public.pagos where reserva_id=r.id)<>1
 or p.pagado_cliente_centavos is distinct from r.total_centavos::bigint
 or (select count(*) from public.hila_lugares where reserva_id=r.id and estado='activo') <> (select coalesce(sum(cantidad),0) from public.detalle_reserva where reserva_id=r.id)
 or exists(select 1 from public.hila_lugares where reserva_id=r.id and estado<>'activo')
 then return jsonb_build_object('ok',false,'error','Pago financiado, parcial o inventario no elegible para este modulo. Requiere revision.'); end if;
 if p_accion='consultar' then return jsonb_build_object('ok',true,'ambiente','produccion','estado','elegible','importe_centavos',r.total_centavos); end if;
 insert into public.hila_reembolsos_prod(reserva_id,operador_id,orden_id,pago_id,referencia_externa,importe_centavos)
 values(r.id,u,i.orden_id,p.referencia_proveedor,i.referencia_externa,r.total_centavos) returning * into c;
 return jsonb_build_object('ok',true,'ambiente','produccion','id',c.id,'estado',c.estado,'importe_centavos',c.importe_centavos);
end $fn$;

create or replace function public.hila_reembolso_datos_prod(p_id uuid,p_reclamar boolean)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare c public.hila_reembolsos_prod%rowtype; claimed boolean:=false;
begin
 select * into c from public.hila_reembolsos_prod where id=p_id for update;
 if not found then return jsonb_build_object('ok',false); end if;
 if p_reclamar and c.estado='preparado' and exists(select 1 from public.hila_configuracion where id and reembolsos_habilitados)
 and exists(select 1 from public.hila_manager_usuarios where usuario_id=c.operador_id and activo and reembolsos_autorizados)
 then
 update public.hila_reembolsos_prod set estado='solicitado',solicitado_en=clock_timestamp() where id=c.id returning * into c;
 claimed:=true;
 end if;
 return jsonb_build_object('ok',true,'ambiente','produccion','id',c.id,'estado',c.estado,'orden_id',c.orden_id,'pago_id',c.pago_id,'referencia_externa',c.referencia_externa,'importe_centavos',c.importe_centavos,'enviar',claimed);
end $fn$;

-- Exclusive to service role, after a verified provider GET. One atomic DB update.
create or replace function public.hila_reembolso_aplicar_prod(p_id uuid,p_ref text,p_importe integer)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare c public.hila_reembolsos_prod%rowtype; r public.reservas%rowtype; n integer;
begin
 -- Keep the same lock ordering as authorization: reservation, then ledger.
 select * into c from public.hila_reembolsos_prod where id=p_id;
 if not found then raise exception 'Caso inexistente'; end if;
 select * into strict r from public.reservas where id=c.reserva_id for update;
 select * into strict c from public.hila_reembolsos_prod where id=p_id for update;
 if p_ref is null or p_ref !~ '^REF[A-Z0-9]{1,80}$' or p_ref like 'REFTST%' or p_importe is distinct from c.importe_centavos then raise exception 'Reembolso incompatible'; end if;
 if c.estado='confirmado' then
 if c.referencia_reembolso is distinct from p_ref then raise exception 'Referencia diferente'; end if;
 return jsonb_build_object('ok',true,'ambiente','produccion','estado','confirmado'); end if;
 if c.estado<>'solicitado' or r.estado<>'pagada' or r.total_centavos<>p_importe then raise exception 'Reserva requiere revision'; end if;
 perform 1 from public.salidas where id in (select salida_id from public.detalle_reserva where reserva_id=r.id) order by id for update;
 update public.pagos set estado='reembolsado' where reserva_id=r.id and referencia_proveedor=c.pago_id and orden_proveedor=c.orden_id and estado='aprobado' and monto_centavos=p_importe;
 if not found then raise exception 'Pago no conciliado'; end if;
 update public.hila_lugares set estado='cancelado',cancelado_en=clock_timestamp() where reserva_id=r.id and estado='activo';
 get diagnostics n=row_count;
 if n<=0 or n<>(select coalesce(sum(cantidad),0) from public.detalle_reserva where reserva_id=r.id) then raise exception 'Inventario requiere revision'; end if;
 update public.reservas set estado='reembolsada' where id=r.id;
 update public.hila_reembolsos_prod set estado='confirmado',referencia_reembolso=p_ref,aplicado_en=clock_timestamp() where id=c.id;
 return jsonb_build_object('ok',true,'ambiente','produccion','estado','confirmado','lugares_liberados',n);
end $fn$;

revoke all on function public.hila_manager_reembolso_prod(uuid,integer,text),public.hila_reembolso_datos_prod(uuid,boolean),public.hila_reembolso_aplicar_prod(uuid,text,integer) from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_reembolso_prod(uuid,integer,text) to authenticated;
grant execute on function public.hila_reembolso_datos_prod(uuid,boolean),public.hila_reembolso_aplicar_prod(uuid,text,integer) to service_role;

create or replace function public.hila_manager_panel()
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare filas jsonb; metricas jsonb; u uuid;
begin
 u:=public.hila_manager_autorizar();
 if exists(select 1 from public.reservas r where r.estado='pagada' and not exists(
  select 1 from public.hila_checkout_intentos i join public.pagos p on p.reserva_id=r.id and p.orden_proveedor=i.orden_id
  where i.reserva_id=r.id and i.estado='confirmado' and p.estado='aprobado' and p.verificado_en is not null and p.monto_centavos=r.total_centavos))
 then raise exception 'Hay compras pendientes de conciliacion administrativa'; end if;
 with recientes as (
  select r.*,i.orden_id from public.reservas r join public.hila_checkout_intentos i on i.reserva_id=r.id
  where r.estado in ('pagada','reembolsada') and i.estado='confirmado' order by r.pagada_en desc,r.id limit 100
 )
 select coalesce(jsonb_agg(jsonb_build_object(
 'id',r.id,'orden_id',r.orden_id,'nombre_organizador',r.nombre_comprador,'cantidad',r.cantidad,'total_centavos',r.total_centavos,
 'pagada_en',r.pagada_en,'estado',r.estado,'cantidad_activa',(select count(*) from public.participantes p where p.reserva_id=r.id and exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo')),
 'reembolso_parcial_centavos',0,
 'experiencias',(select coalesce(jsonb_agg(jsonb_build_object('salida_id',s.id,'nombre',e.nombre,'fecha',s.fecha_salida,
 'lugares_activos',(select count(*) from public.hila_lugares l where l.reserva_id=r.id and l.salida_id=s.id and l.estado='activo'),'lugares_originales',d.cantidad) order by s.fecha_salida,e.nombre),'[]'::jsonb)
 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id where d.reserva_id=r.id),
 'participantes',(select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'numero',p.numero,'estado',case when not exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo') then 'cancelado' else p.estado end,
 'nombre_completo',case when p.estado='completado' then nullif(btrim(concat_ws(' ',p.nombre,p.apellido)),'') else null end,
 'ficha_disponible',public.hila_manager_ficha_disponible_prod(p.id,u),
 'salidas_canceladas',array(select l.salida_id from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='cancelado' order by l.salida_id)) order by p.numero),'[]'::jsonb)
 from public.participantes p where p.reserva_id=r.id),'correos_enviados',0
 ) order by r.pagada_en desc,r.id),'[]'::jsonb) into filas from recientes r;
 select jsonb_build_object('reservas',count(*),'total_centavos',coalesce(sum(r.total_centavos),0),
 'lugares',coalesce(sum((select count(*) from public.participantes p where p.reserva_id=r.id and exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo'))),0),
 'completados',coalesce(sum((select count(*) from public.participantes p where p.reserva_id=r.id and p.estado='completado' and exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo'))),0),
 'apartados_pendientes',(select count(*) from public.reservas a where a.estado='pendiente')) into metricas
 from public.reservas r where r.estado='pagada';
 return jsonb_build_object('ok',true,'ambiente','produccion','reservas',filas,'metricas',metricas,'cancelaciones_habilitadas',((select reembolsos_habilitados from public.hila_configuracion where id) and exists(select 1 from public.hila_manager_usuarios where usuario_id=u and activo and reembolsos_autorizados)));
end $fn$;

create or replace function public.hila_manager_asistencia_prod(p_reserva_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare r public.reservas%rowtype; salidas jsonb; personas jsonb; u uuid;
begin
 u:=public.hila_manager_autorizar();
 select * into r from public.reservas where id=p_reserva_id and estado in ('pagada','reembolsada');
 if not found then return jsonb_build_object('ok',false,'error','Reserva no disponible.'); end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'nombre',e.nombre,'fecha',s.fecha_salida,'precio_centavos',d.precio_unitario_centavos) order by s.fecha_salida,s.id),'[]'::jsonb) into salidas
 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id where d.reserva_id=r.id;
 select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'numero',p.numero,'estado',case when not exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo') then 'cancelado' else p.estado end,
 'nombre_completo',case when p.estado='completado' then nullif(btrim(concat_ws(' ',p.nombre,p.apellido)),'') else null end,
 'registro_completo',p.estado='completado','ficha_disponible',public.hila_manager_ficha_disponible_prod(p.id,u),
 'salidas_canceladas',array(select l.salida_id from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='cancelado' order by l.salida_id)) order by p.numero),'[]'::jsonb) into personas
 from public.participantes p where p.reserva_id=r.id;
 if jsonb_array_length(personas)<>r.cantidad or jsonb_array_length(salidas)=0 or
 (select count(*) from public.hila_lugares where reserva_id=r.id)<>r.cantidad*jsonb_array_length(salidas)
 then return jsonb_build_object('ok',false,'error','Asignaciones pendientes de revision.'); end if;
 return jsonb_build_object('ok',true,'ambiente','produccion','estado_reserva',r.estado,'cancelacion_por_experiencia',false,
 'salidas',salidas,'participantes',personas,'casos','[]'::jsonb);
end $fn$;



do $regresion$
begin
 if has_function_privilege('anon','public.hila_manager_reembolso_prod(uuid,integer,text)','EXECUTE')
 or has_function_privilege('authenticated','public.hila_reembolso_datos_prod(uuid,boolean)','EXECUTE')
 or has_function_privilege('authenticated','public.hila_reembolso_aplicar_prod(uuid,text,integer)','EXECUTE')
 or has_table_privilege('authenticated','public.hila_reembolsos_prod','SELECT,INSERT,UPDATE,DELETE')
 or not has_function_privilege('authenticated','public.hila_manager_reembolso_prod(uuid,integer,text)','EXECUTE')
 then raise exception 'Permisos de reembolso incorrectos'; end if;
end $regresion$;
commit;
select 'HILA PROD: reembolsos totales instalados' as resultado,
 (select reembolsos_habilitados from public.hila_configuracion where id) as reembolsos_habilitados,
 (select count(*) from public.hila_reembolsos_prod) as casos,
 (select count(*) from public.hila_manager_usuarios where activo and reembolsos_autorizados) as operadores_autorizados;
