-- HILA QA: datos mínimos de identificación de orden y asistencia, solo para Manager autorizado.
-- El nombre del comprador no existe en el checkout QA; se muestra el organizador (P1) si registró su nombre.
-- No modifica reservas, pagos, participantes, fichas ni cupos. No llama a Mercado Pago.
begin;
select public.hila_checkout_qa_bloquear();
do $$ begin
 if not exists(select 1 from pg_proc where oid=to_regprocedure('public.hila_manager_cancelacion_contexto_qa(uuid)') and position('cancelacion_por_experiencia_qa' in prosrc)>0) then raise exception 'Instala primero 202612290027'; end if;
end $$;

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
 select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'numero',p.numero,'estado',case when p.cancelado_qa then 'cancelado' else p.estado end,'nombre_completo',case when p.estado='completado' then nullif(btrim(concat_ws(' ',p.nombre,p.apellido)),'') else null end,'registro_completo',p.estado='completado','ficha_disponible',p.estado='completado' and not p.cancelado_qa and r.estado='pagada' and exists(select 1 from public.fichas_salud f where f.participante_id=p.id and f.consentimiento_revocado_en is null) and exists(select 1 from public.contactos_emergencia e where e.participante_id=p.id),'salidas_canceladas',array(select k.salida_id from public.hila_cupos_cancelados_qa k where k.reserva_id=p.reserva_id and k.numero=p.numero order by k.salida_id)) order by p.numero),'[]') into personas
 from public.participantes p where p.reserva_id=r.id;
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'estado',c.estado,'creado_en',c.creado_en,'solicitud',c.solicitud,'estimacion',c.estimacion,'reembolso',(select jsonb_build_object('estado',f.estado,'tipo',f.tipo,'precio_reserva_centavos',f.precio_reserva_centavos,'importe_centavos',f.importe_centavos,'creado_en',f.creado_en,'confirmado_en',f.confirmado_en,'pagado_mp_centavos',f.pagado_mp_centavos,'mensualidades_mp',f.mensualidades_mp,'reembolso_mp_centavos',f.reembolso_mp_centavos,'aplicado_en',f.aplicado_en,'lugares_liberados',f.lugares_liberados) from public.hila_reembolsos_qa f where f.solicitud_id=c.id)) order by c.creado_en desc),'[]') into casos
 from (select * from public.hila_cancelaciones_qa where reserva_id=r.id order by creado_en desc limit 20) c;
 return jsonb_build_object('ok',true,'ambiente','prueba','total_centavos',r.total_centavos,'orden_id',(select i.orden_id from public.intentos_checkout_qa i where i.id=r.id and i.confirmado_en is not null),'estado_reserva',r.estado,'reembolsos_parciales_qa',true,'aplicar_cupos_parciales_qa',true,'cancelacion_por_experiencia_qa',true,'fecha_pago',(r.pagada_en at time zone 'America/Mexico_City')::date,'hoy',(now() at time zone 'America/Mexico_City')::date,'salidas',salidas,'participantes',personas,'casos',casos);
end $$;

create or replace function public.hila_manager_panel_qa()
returns jsonb language plpgsql security definer set search_path='' as $$
declare rows jsonb; stats jsonb;
begin
 perform public.hila_manager_autorizar_qa();
 with elegibles as (
   select r.id,r.cantidad,r.total_centavos,r.pagada_en,r.estado,i.orden_id from public.reservas r
   join public.intentos_checkout_qa i on i.id=r.id and i.confirmado_en is not null
   where r.es_prueba and ((r.estado='pagada' and exists(select 1 from public.pagos p where p.reserva_id=r.id and p.estado='aprobado' and p.verificado_en is not null and p.referencia_proveedor=i.orden_id and p.monto_centavos=r.total_centavos))
    or (r.estado='reembolsada' and exists(select 1 from public.hila_reembolsos_qa f join public.pagos p on p.reserva_id=f.reserva_id and p.referencia_proveedor=f.orden_id where f.reserva_id=r.id and f.estado='confirmado' and f.aplicado_en is not null and p.estado='reembolsado' and p.monto_centavos=r.total_centavos and f.orden_id=i.orden_id)))
 ), recientes as (select * from elegibles order by pagada_en desc,id limit 100)
 select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'orden_id',r.orden_id,'nombre_organizador',(select nullif(btrim(concat_ws(' ',p.nombre,p.apellido)),'') from public.participantes p where p.reserva_id=r.id and p.numero=1 and p.estado='completado'),'cantidad',r.cantidad,'total_centavos',r.total_centavos,'pagada_en',r.pagada_en,'estado',r.estado,'cantidad_activa',(select count(*) from public.participantes p where p.reserva_id=r.id and not p.cancelado_qa),'reembolso_parcial_centavos',coalesce((select f.importe_centavos from public.hila_reembolsos_qa f where f.reserva_id=r.id and f.tipo='parcial' and f.estado='confirmado' and f.aplicado_en is not null),0),
  'experiencias',(select coalesce(jsonb_agg(jsonb_build_object('salida_id',s.id,'nombre',e.nombre,'fecha',s.fecha_salida,'lugares_activos',case when r.estado='reembolsada' then 0 else d.cantidad-public.hila_cantidad_cancelada_qa(d.reserva_id,d.salida_id) end,'lugares_originales',d.cantidad) order by s.fecha_salida,e.nombre),'[]'::jsonb) from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id where d.reserva_id=r.id),
  'participantes',(select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'numero',p.numero,'estado',case when p.cancelado_qa then 'cancelado' else p.estado end,'salidas_canceladas',array(select k.salida_id from public.hila_cupos_cancelados_qa k where k.reserva_id=p.reserva_id and k.numero=p.numero order by k.salida_id),'experiencias_canceladas',array(select e2.nombre from public.hila_cupos_cancelados_qa k join public.salidas s2 on s2.id=k.salida_id join public.experiencias e2 on e2.id=s2.experiencia_id where k.reserva_id=p.reserva_id and k.numero=p.numero order by s2.fecha_salida,e2.nombre)) order by p.numero),'[]'::jsonb) from public.participantes p where p.reserva_id=r.id),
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

revoke all on function public.hila_manager_cancelacion_contexto_qa(uuid) from public,anon,authenticated,service_role;
revoke all on function public.hila_manager_panel_qa() from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_cancelacion_contexto_qa(uuid) to authenticated;
grant execute on function public.hila_manager_panel_qa() to authenticated;
do $$ begin
 if has_function_privilege('anon','public.hila_manager_cancelacion_contexto_qa(uuid)','EXECUTE')
 or has_function_privilege('anon','public.hila_manager_panel_qa()','EXECUTE')
 or not has_function_privilege('authenticated','public.hila_manager_panel_qa()','EXECUTE')
 or not has_function_privilege('authenticated','public.hila_manager_cancelacion_contexto_qa(uuid)','EXECUTE')
 then raise exception 'Permisos de Manager incorrectos'; end if;
 perform public.hila_checkout_qa_bloquear();
end $$;
commit;
select 'Vista por orden y asistencia nominativa QA instalada. Sin cambios en pagos ni cupos.' as resultado,
(select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
