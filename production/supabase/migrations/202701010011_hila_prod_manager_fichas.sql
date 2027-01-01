-- HILA PROD 011: habilitar disponibilidad de ficha para operadores autorizados.
-- No cambia reservas, pagos, registros, permisos de operadores ni flags de venta.
begin;
do $preflight$
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion')
 or to_regprocedure('public.hila_manager_ficha_prod(uuid,text)') is null
 or to_regprocedure('public.hila_manager_asistencia_prod(uuid)') is null
 then raise exception 'Instalar 011 exclusivamente en Hila-prod despues de 007'; end if;
end $preflight$;

create or replace function public.hila_manager_ficha_disponible_prod(p_participante_id uuid,p_usuario_id uuid)
returns boolean language sql stable security definer set search_path='' as $fn$
 select exists(select 1 from public.hila_manager_usuarios u where u.usuario_id=p_usuario_id and u.activo and u.fichas_autorizadas)
 and exists(select 1 from public.participantes p
 join public.reservas r on r.id=p.reserva_id
 join public.fichas_salud f on f.participante_id=p.id and f.consentimiento_revocado_en is null
 join public.contactos_emergencia c on c.participante_id=p.id
 where p.id=p_participante_id and p.estado='completado' and r.estado='pagada'
 and exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo'));
$fn$;
revoke all on function public.hila_manager_ficha_disponible_prod(uuid,uuid) from public,anon,authenticated,service_role;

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
  where r.estado='pagada' and i.estado='confirmado' order by r.pagada_en desc,r.id limit 100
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
 return jsonb_build_object('ok',true,'ambiente','produccion','reservas',filas,'metricas',metricas,'cancelaciones_habilitadas',false);
end $fn$;

create or replace function public.hila_manager_asistencia_prod(p_reserva_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare r public.reservas%rowtype; salidas jsonb; personas jsonb; u uuid;
begin
 u:=public.hila_manager_autorizar();
 select * into r from public.reservas where id=p_reserva_id and estado='pagada';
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
 return jsonb_build_object('ok',true,'ambiente','produccion','estado_reserva',r.estado,'cancelacion_por_experiencia',true,
 'salidas',salidas,'participantes',personas,'casos','[]'::jsonb);
end $fn$;


revoke all on function public.hila_manager_panel(),public.hila_manager_asistencia_prod(uuid) from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_panel(),public.hila_manager_asistencia_prod(uuid) to authenticated;

do $regresion$
begin
 if has_function_privilege('anon','public.hila_manager_ficha_disponible_prod(uuid,uuid)','EXECUTE')
 or has_function_privilege('authenticated','public.hila_manager_ficha_disponible_prod(uuid,uuid)','EXECUTE')
 or has_function_privilege('service_role','public.hila_manager_ficha_disponible_prod(uuid,uuid)','EXECUTE')
 or has_function_privilege('anon','public.hila_manager_ficha_prod(uuid,text)','EXECUTE')
 or not has_function_privilege('authenticated','public.hila_manager_ficha_prod(uuid,text)','EXECUTE')
 or public.hila_manager_ficha_disponible_prod(null,null)
 then raise exception 'Permisos de ficha incorrectos'; end if;
end $regresion$;
commit;
select 'HILA PROD: fichas privadas conectadas' as resultado,
 (select count(*) from public.hila_manager_usuarios where activo) as operadores_activos,
 (select count(*) from public.hila_manager_usuarios where activo and fichas_autorizadas) as operadores_autorizados,
 (select count(*) from public.participantes where estado='completado') as registros_completos;
