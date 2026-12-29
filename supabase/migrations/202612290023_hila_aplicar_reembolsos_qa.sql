-- HILA QA: conciliación y liberación de cupos por reembolso completo confirmado.
-- Conserva reserva, detalles, participantes, pagos, intentos y auditoría. No llama al proveedor.
begin;
select public.hila_checkout_qa_bloquear();
alter table public.hila_reembolsos_qa
 add column if not exists aplicado_en timestamptz,
 add column if not exists aplicado_por uuid,
 add column if not exists lugares_liberados integer;

create or replace function public.hila_reembolso_aplicar_interno_qa(p_id uuid,p_operador uuid)
returns jsonb language plpgsql set search_path='' as $$
declare f public.hila_reembolsos_qa; r public.reservas; c public.hila_cancelaciones_qa; n integer; lugares integer;
begin
 perform public.hila_checkout_qa_bloquear();
 select * into f from public.hila_reembolsos_qa where solicitud_id=p_id for update;
 if f.solicitud_id is null or f.estado<>'confirmado' or f.referencia_reembolso is null or f.confirmado_en is null
 or f.reembolso_mp_centavos is null or (f.reembolso_mp_centavos<>f.importe_centavos and f.reembolso_mp_centavos is distinct from f.pagado_mp_centavos)
 then raise exception using errcode='22023',message='No hay devolución QA completa confirmada'; end if;
 select * into r from public.reservas where id=f.reserva_id for update;
 if r.id is null or not r.es_prueba or r.total_centavos<>f.importe_centavos then raise exception 'Reserva no coincide con devolución QA'; end if;
 if f.aplicado_en is not null then
  if r.estado<>'reembolsada' or not exists(select 1 from public.pagos p where p.reserva_id=r.id and p.referencia_proveedor=f.orden_id and p.estado='reembolsado' and p.monto_centavos=r.total_centavos) then raise exception 'Conciliación QA inconsistente'; end if;
  return jsonb_build_object('ok',true,'ambiente','prueba','lugares_liberados',f.lugares_liberados,'reintento',true);
 end if;
 select * into c from public.hila_cancelaciones_qa where id=p_id;
 if c.reserva_id is distinct from r.id or c.estado<>'pendiente_revision' or c.estimacion->>'politica' is distinct from 'HILA-QA-v3'
 or c.solicitud->>'solucion' is distinct from 'reembolso' or (c.estimacion->>'total_estimado_centavos')::integer is distinct from r.total_centavos
 or r.estado<>'pagada'
 or not exists(select 1 from public.intentos_checkout_qa i where i.id=r.id and i.orden_id=f.orden_id and i.total_centavos=r.total_centavos and i.confirmado_en is not null)
 or (select count(*) from public.pagos p where p.reserva_id=r.id)<>1
 or not exists(select 1 from public.pagos p where p.reserva_id=r.id and p.referencia_proveedor=f.orden_id and p.estado='aprobado' and p.monto_centavos=r.total_centavos and p.verificado_en is not null)
 then raise exception 'La solicitud, reserva o pago QA no coincide'; end if;
 select coalesce(sum(d.cantidad),0)::integer into lugares from public.detalle_reserva d where d.reserva_id=r.id;
 if lugares<=0 or lugares is distinct from (c.estimacion->>'lugares_afectados')::integer
 or exists(select 1 from public.detalle_reserva d where d.reserva_id=r.id and d.cantidad<>r.cantidad)
 then raise exception 'La devolución no cubre todos los lugares'; end if;
 -- La capacidad se calcula desde reservas pagadas. No editar capacidad ni borrar participantes.
 update public.pagos set estado='reembolsado' where reserva_id=r.id and referencia_proveedor=f.orden_id and estado='aprobado';
 get diagnostics n=row_count;
 if n<>1 then raise exception 'Pago QA no actualizado'; end if;
 update public.reservas set estado='reembolsada' where id=r.id and es_prueba and estado='pagada';
 get diagnostics n=row_count;
 if n<>1 then raise exception 'Reserva QA no actualizada'; end if;
 update public.hila_reembolsos_qa set aplicado_en=now(),aplicado_por=p_operador,lugares_liberados=lugares where solicitud_id=p_id;
 return jsonb_build_object('ok',true,'ambiente','prueba','lugares_liberados',lugares,'reintento',false);
end $$;
revoke all on function public.hila_reembolso_aplicar_interno_qa(uuid,uuid) from public,anon,authenticated,service_role;

-- Útil para una devolución confirmada antes de esta migración. No envía otro reembolso.
create or replace function public.hila_manager_aplicar_reembolso_qa(p_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid; 
begin
 u:=public.hila_manager_autorizar_qa();
 return public.hila_reembolso_aplicar_interno_qa(p_id,u);
end $$;
revoke all on function public.hila_manager_aplicar_reembolso_qa(uuid) from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_aplicar_reembolso_qa(uuid) to authenticated;

-- Los futuros reembolsos confirmados se aplican en la misma transacción de BD.
create or replace function public.hila_reembolso_resultado_fin_qa(p_id uuid,p_orden_id text,p_importe_centavos integer,p_estado text,p_referencia text,p_reembolso_mp_centavos integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare f public.hila_reembolsos_qa; fallo jsonb:=jsonb_build_object('ok',false,'ambiente','prueba');
begin
 perform public.hila_checkout_qa_bloquear();
 if p_estado is null or p_estado not in ('revision','confirmado') or (p_estado='confirmado' and (p_referencia is null or p_referencia !~ '^REF[A-Z0-9]{1,80}$' or p_reembolso_mp_centavos is null)) or (p_estado='revision' and (p_referencia is not null or p_reembolso_mp_centavos is not null))
 then return fallo||jsonb_build_object('error','Resultado inválido.'); end if;
 select * into f from public.hila_reembolsos_qa where solicitud_id=p_id for update;
 if f.solicitud_id is null or f.orden_id is distinct from p_orden_id or f.importe_centavos is distinct from p_importe_centavos then return fallo||jsonb_build_object('error','Resultado no vinculado.'); end if;
 if p_estado='confirmado' and p_reembolso_mp_centavos<>f.importe_centavos and p_reembolso_mp_centavos is distinct from f.pagado_mp_centavos
 then return fallo||jsonb_build_object('error','Importe del proveedor no coincide.'); end if;
 if f.estado='confirmado' then
  if p_estado='confirmado' and (f.referencia_reembolso is distinct from p_referencia or (f.reembolso_mp_centavos is not null and f.reembolso_mp_centavos is distinct from p_reembolso_mp_centavos)) then return fallo||jsonb_build_object('error','Referencia o importe diferente.'); end if;
  if f.reembolso_mp_centavos is not null then perform public.hila_reembolso_aplicar_interno_qa(p_id,null); end if;
  return jsonb_build_object('ok',true,'ambiente','prueba','estado','confirmado','reembolso_mp_centavos',f.reembolso_mp_centavos);
 end if;
 update public.hila_reembolsos_qa set estado=p_estado,referencia_reembolso=p_referencia,reembolso_mp_centavos=p_reembolso_mp_centavos,confirmado_en=case when p_estado='confirmado' then now() else null end where solicitud_id=p_id;
 if p_estado='confirmado' then perform public.hila_reembolso_aplicar_interno_qa(p_id,null); end if;
 return jsonb_build_object('ok',true,'ambiente','prueba','estado',p_estado,'reembolso_mp_centavos',p_reembolso_mp_centavos);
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
 select coalesce(jsonb_agg(jsonb_build_object('numero',p.numero,'estado',p.estado) order by p.numero),'[]') into personas
 from public.participantes p where p.reserva_id=r.id;
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'estado',c.estado,'creado_en',c.creado_en,'solicitud',c.solicitud,'estimacion',c.estimacion,'reembolso',(select jsonb_build_object('estado',f.estado,'importe_centavos',f.importe_centavos,'creado_en',f.creado_en,'confirmado_en',f.confirmado_en,'pagado_mp_centavos',f.pagado_mp_centavos,'mensualidades_mp',f.mensualidades_mp,'reembolso_mp_centavos',f.reembolso_mp_centavos,'aplicado_en',f.aplicado_en,'lugares_liberados',f.lugares_liberados) from public.hila_reembolsos_qa f where f.solicitud_id=c.id)) order by c.creado_en desc),'[]') into casos
 from (select * from public.hila_cancelaciones_qa where reserva_id=r.id order by creado_en desc limit 20) c;
 return jsonb_build_object('ok',true,'ambiente','prueba','total_centavos',r.total_centavos,'estado_reserva',r.estado,'fecha_pago',(r.pagada_en at time zone 'America/Mexico_City')::date,'hoy',(now() at time zone 'America/Mexico_City')::date,'salidas',salidas,'participantes',personas,'casos',casos);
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
 select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'cantidad',r.cantidad,'total_centavos',r.total_centavos,'pagada_en',r.pagada_en,'estado',r.estado,
  'experiencias',(select coalesce(jsonb_agg(jsonb_build_object('nombre',e.nombre,'fecha',s.fecha_salida) order by s.fecha_salida,e.nombre),'[]'::jsonb) from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id where d.reserva_id=r.id),
  'participantes',(select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'numero',p.numero,'estado',p.estado) order by p.numero),'[]'::jsonb) from public.participantes p where p.reserva_id=r.id),
  'correos_enviados',(select count(*) from public.correos_qa c where c.reserva_id=r.id and c.estado='enviado')
 ) order by r.pagada_en desc,r.id),'[]'::jsonb) into rows from recientes r;
 with elegibles as (
  select r.id,r.cantidad,r.total_centavos from public.reservas r join public.intentos_checkout_qa i on i.id=r.id and i.confirmado_en is not null
  where r.es_prueba and r.estado='pagada' and exists(select 1 from public.pagos p where p.reserva_id=r.id and p.estado='aprobado' and p.verificado_en is not null and p.referencia_proveedor=i.orden_id and p.monto_centavos=r.total_centavos)
 )
 select jsonb_build_object('reservas',count(*),'total_centavos',coalesce(sum(e.total_centavos),0),'lugares',coalesce(sum(e.cantidad),0),
 'completados',(select count(*) from public.participantes p join elegibles v on v.id=p.reserva_id where p.estado='completado')) into stats from elegibles e;
 return jsonb_build_object('ok',true,'ambiente','prueba','metricas',stats,'reservas',rows);
end $$;

do $$ begin
 if has_function_privilege('authenticated','public.hila_reembolso_aplicar_interno_qa(uuid,uuid)','EXECUTE')
 or has_function_privilege('anon','public.hila_manager_aplicar_reembolso_qa(uuid)','EXECUTE')
 or has_function_privilege('authenticated','public.hila_reembolso_resultado_fin_qa(uuid,text,integer,text,text,integer)','EXECUTE')
 then raise exception 'Permisos de conciliación inesperados'; end if;
 perform public.hila_checkout_qa_bloquear();
end $$;
commit;
select 'Liberación de cupos por devolución completa QA instalada.' as resultado,
 (select count(*) from public.hila_reembolsos_qa where estado='confirmado' and aplicado_en is null) as pendientes_aplicar,
 (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
