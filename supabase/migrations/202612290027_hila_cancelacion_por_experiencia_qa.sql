-- V2 QA: primera devolución parcial para una selección de experiencias y participantes.
-- No cambia compras históricas ni envía devoluciones. Se conserva una devolución por orden.
begin;
select public.hila_checkout_qa_bloquear();
do $$ begin
 if not exists(select 1 from pg_proc where oid=to_regprocedure('public.hila_manager_reembolso_preparar_qa(uuid,text)') and position('hila_cupos_cancelados_qa' in prosrc)>0) then raise exception 'Instala primero 202612290026'; end if;
end $$;

create or replace function public.hila_manager_reembolso_preparar_qa(p_id uuid,p_accion text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid; c public.hila_cancelaciones_qa; f public.hila_reembolsos_qa; r public.reservas; q jsonb; orden text;
 ss uuid[]; nn integer[]; monto integer; modo text; fallo jsonb:=jsonb_build_object('ok',false,'ambiente','prueba');
begin
 u:=public.hila_manager_autorizar_qa();
 if p_accion is null or p_accion not in ('consultar','iniciar') then return fallo||jsonb_build_object('error','Acción inválida.'); end if;
 select * into c from public.hila_cancelaciones_qa where id=p_id;
 if c.id is null then return fallo||jsonb_build_object('error','Solicitud no encontrada.'); end if;
 perform pg_advisory_xact_lock(hashtextextended(c.reserva_id::text,180018));
 select * into c from public.hila_cancelaciones_qa where id=p_id;
 select * into f from public.hila_reembolsos_qa where reserva_id=c.reserva_id;
 if f.solicitud_id is not null then
  if f.solicitud_id<>p_id then return fallo||jsonb_build_object('error','Esta reserva ya tiene un intento de reembolso QA.'); end if;
  return jsonb_build_object('ok',true,'ambiente','prueba','solicitud_id',p_id,'reserva_id',f.reserva_id,'orden_id',f.orden_id,
   'importe_centavos',f.importe_centavos,'precio_reserva_centavos',f.precio_reserva_centavos,'tipo',f.tipo,'estado',f.estado,'enviar',false,'pagado_mp_centavos',f.pagado_mp_centavos,'mensualidades_mp',f.mensualidades_mp,'transaccion_mp_id',f.transaccion_mp_id,'reembolso_mp_centavos',f.reembolso_mp_centavos);
 end if;
 r:=public.hila_cancelacion_reserva_qa(c.reserva_id);
 if r.id is null or c.estado<>'pendiente_revision' or c.estimacion->>'politica' is distinct from 'HILA-QA-v3'
 or c.solicitud->>'solucion' is distinct from 'reembolso'
 then return fallo||jsonb_build_object('error','Solo se admite una solicitud vigente QA v3 de reembolso.'); end if;
 monto:=(c.estimacion->>'total_estimado_centavos')::integer;
 if monto is null or monto<=0 or monto>r.total_centavos then return fallo||jsonb_build_object('error','Importe de reembolso fuera del pago original.'); end if;
 modo:=case when monto=r.total_centavos then 'total' else 'parcial' end;
 select array_agg(v::uuid order by v::uuid) into ss from jsonb_array_elements_text(c.solicitud->'salidas') v;
 select array_agg(v::integer order by v::integer) into nn from jsonb_array_elements_text(c.solicitud->'numeros') v;
 -- Do not send money for a cancellation that cannot yet be applied to the inventory.
 if (select count(*) from public.pagos p where p.reserva_id=r.id)<>1
 or (select count(*) from public.participantes p where p.reserva_id=r.id)<>r.cantidad
 or exists(select 1 from public.participantes p where p.reserva_id=r.id and p.cancelado_qa)
 or exists(select 1 from public.hila_cupos_cancelados_qa k where k.reserva_id=r.id)
 or exists(select 1 from public.detalle_reserva d where d.reserva_id=r.id and d.cantidad<>r.cantidad)
 then return fallo||jsonb_build_object('error','La reserva requiere conciliación previa; no se enviará dinero.'); end if;
 if cardinality(ss) is null or cardinality(ss)<1 or cardinality(ss) is distinct from (select count(*)::integer from public.detalle_reserva d where d.reserva_id=r.id and d.salida_id=any(ss))
 or cardinality(nn) is null or cardinality(nn)<1 or cardinality(nn) is distinct from (select count(*)::integer from public.participantes p where p.reserva_id=r.id and p.numero=any(nn))
 or (modo='total' and (cardinality(nn) is distinct from r.cantidad or cardinality(ss) is distinct from (select count(*)::integer from public.detalle_reserva where reserva_id=r.id)))
 or (modo='parcial' and cardinality(nn)=r.cantidad and cardinality(ss)=(select count(*)::integer from public.detalle_reserva where reserva_id=r.id))
 then return fallo||jsonb_build_object('error','Esta resolución aún requiere revisión manual: la devolución debe cubrir todos los lugares originales si es total, o un subconjunto de lugares si es parcial. No se enviará ninguna devolución.'); end if;
 if (c.estimacion->>'lugares_afectados')::integer is distinct from cardinality(ss)*cardinality(nn)
 then return fallo||jsonb_build_object('error','Los lugares no coinciden con la solicitud.'); end if;
 q:=public.hila_cancelacion_calcular_auto_qa(r.id,ss,nn,c.solicitud->>'motivo','reembolso',(c.solicitud->>'fecha_aviso')::date);
 if q->>'ok' is distinct from 'true' or (q->>'total_estimado_centavos')::integer is distinct from monto or (q->>'lugares_afectados')::integer is distinct from (c.estimacion->>'lugares_afectados')::integer
 then return fallo||jsonb_build_object('error','La estimación ya no coincide con la compra.'); end if;
 select i.orden_id into orden from public.intentos_checkout_qa i where i.id=r.id and i.confirmado_en is not null;
 if orden is null or orden !~ '^ORDTST[A-Z0-9]{1,64}$' then return fallo||jsonb_build_object('error','Orden de prueba no vinculada.'); end if;
 if p_accion='iniciar' then
  insert into public.hila_reembolsos_qa(solicitud_id,reserva_id,orden_id,importe_centavos,operador,tipo,precio_reserva_centavos) values(p_id,r.id,orden,monto,u,modo,r.total_centavos);
 end if;
 return jsonb_build_object('ok',true,'ambiente','prueba','solicitud_id',p_id,'reserva_id',r.id,'orden_id',orden,'importe_centavos',monto,'precio_reserva_centavos',r.total_centavos,'tipo',modo,
  'estado',case when p_accion='iniciar' then 'solicitado' else 'elegible' end,'enviar',p_accion='iniciar');
end $$;

create or replace function public.hila_aplicar_parcial_interno_qa(p_id uuid,p_operador uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare f public.hila_reembolsos_qa; r public.reservas; c public.hila_cancelaciones_qa; ss uuid[]; nn integer[]; lugares integer; n integer; total_salidas integer; personas_canceladas integer;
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
 -- Un subconjunto de lugares (producto de las salidas y los participantes elegidos).
 select count(*)::integer into total_salidas from public.detalle_reserva d where d.reserva_id=r.id;
 if cardinality(nn) is null or cardinality(nn)<1 or cardinality(nn)>r.cantidad
 or cardinality(ss) is null or cardinality(ss)<1
 or (cardinality(nn)=r.cantidad and cardinality(ss)=total_salidas)
 or cardinality(ss) is distinct from (select count(*)::integer from public.detalle_reserva d where d.reserva_id=r.id and d.salida_id=any(ss) and d.cantidad=r.cantidad)
 or cardinality(nn) is distinct from (select count(distinct v)::integer from unnest(nn) v)
 or cardinality(nn) is distinct from (select count(*)::integer from public.participantes p where p.reserva_id=r.id and p.numero=any(nn))
 then return fallo||jsonb_build_object('error','La devolución parcial debe afectar un subconjunto de lugares de la reserva.'); end if;
 lugares:=cardinality(nn)*cardinality(ss);
 if lugares is distinct from (c.estimacion->>'lugares_afectados')::integer then return fallo||jsonb_build_object('error','Los lugares no coinciden con la estimación.'); end if;
 personas_canceladas:=case when cardinality(ss)=total_salidas then cardinality(nn) else 0 end;
 if f.aplicado_en is not null then
  if f.lugares_liberados is distinct from lugares or (select count(*) from public.hila_cupos_cancelados_qa k where k.solicitud_id=p_id)<>lugares
  or (select count(*) from public.participantes p where p.reserva_id=r.id and p.numero=any(nn) and p.cancelado_qa)<>personas_canceladas
  or exists(select 1 from public.hila_cupos_cancelados_qa k where k.solicitud_id=p_id and (k.reserva_id<>r.id or not(k.salida_id=any(ss)) or not(k.numero=any(nn))))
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
 update public.participantes set cancelado_qa=true where reserva_id=r.id and numero=any(nn) and not cancelado_qa and cardinality(ss)=total_salidas;
 get diagnostics n=row_count;
 if n<>personas_canceladas then raise exception 'Los estados de participantes no coinciden con sus experiencias activas'; end if;
 -- No se cambian importes originales ni se borra información de salud/compra.
 update public.hila_reembolsos_qa set aplicado_en=clock_timestamp(),aplicado_por=p_operador,lugares_liberados=lugares where solicitud_id=p_id;
 return jsonb_build_object('ok',true,'ambiente','prueba','lugares_liberados',lugares,'reintento',false,'tipo','parcial');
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
 select coalesce(jsonb_agg(jsonb_build_object('numero',p.numero,'estado',case when p.cancelado_qa then 'cancelado' else p.estado end,'salidas_canceladas',array(select k.salida_id from public.hila_cupos_cancelados_qa k where k.reserva_id=p.reserva_id and k.numero=p.numero order by k.salida_id)) order by p.numero),'[]') into personas
 from public.participantes p where p.reserva_id=r.id;
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'estado',c.estado,'creado_en',c.creado_en,'solicitud',c.solicitud,'estimacion',c.estimacion,'reembolso',(select jsonb_build_object('estado',f.estado,'tipo',f.tipo,'precio_reserva_centavos',f.precio_reserva_centavos,'importe_centavos',f.importe_centavos,'creado_en',f.creado_en,'confirmado_en',f.confirmado_en,'pagado_mp_centavos',f.pagado_mp_centavos,'mensualidades_mp',f.mensualidades_mp,'reembolso_mp_centavos',f.reembolso_mp_centavos,'aplicado_en',f.aplicado_en,'lugares_liberados',f.lugares_liberados) from public.hila_reembolsos_qa f where f.solicitud_id=c.id)) order by c.creado_en desc),'[]') into casos
 from (select * from public.hila_cancelaciones_qa where reserva_id=r.id order by creado_en desc limit 20) c;
 return jsonb_build_object('ok',true,'ambiente','prueba','total_centavos',r.total_centavos,'estado_reserva',r.estado,'reembolsos_parciales_qa',true,'aplicar_cupos_parciales_qa',true,'cancelacion_por_experiencia_qa',true,'fecha_pago',(r.pagada_en at time zone 'America/Mexico_City')::date,'hoy',(now() at time zone 'America/Mexico_City')::date,'salidas',salidas,'participantes',personas,'casos',casos);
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
  'experiencias',(select coalesce(jsonb_agg(jsonb_build_object('nombre',e.nombre,'fecha',s.fecha_salida,'lugares_activos',case when r.estado='reembolsada' then 0 else d.cantidad-public.hila_cantidad_cancelada_qa(d.reserva_id,d.salida_id) end,'lugares_originales',d.cantidad) order by s.fecha_salida,e.nombre),'[]'::jsonb) from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id where d.reserva_id=r.id),
  'participantes',(select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'numero',p.numero,'estado',case when p.cancelado_qa then 'cancelado' else p.estado end,'experiencias_canceladas',array(select e2.nombre from public.hila_cupos_cancelados_qa k join public.salidas s2 on s2.id=k.salida_id join public.experiencias e2 on e2.id=s2.experiencia_id where k.reserva_id=p.reserva_id and k.numero=p.numero order by s2.fecha_salida,e2.nombre)) order by p.numero),'[]'::jsonb) from public.participantes p where p.reserva_id=r.id),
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
 if exists(select 1 from public.hila_reembolsos_qa where reserva_id=p_reserva_id and estado in ('solicitado','revision','confirmado')) or exists(select 1 from public.hila_cupos_cancelados_qa where reserva_id=p_reserva_id) or exists(select 1 from public.participantes where reserva_id=p_reserva_id and cancelado_qa) then return jsonb_build_object('ok',false,'revision_cancelacion',true); end if;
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
  and r.es_prueba and r.estado='pagada' and not exists(select 1 from public.hila_reembolsos_qa f where f.reserva_id=r.id and f.estado in ('solicitado','revision','confirmado')) and not exists(select 1 from public.hila_cupos_cancelados_qa k where k.reserva_id=r.id) and not exists(select 1 from public.participantes p where p.reserva_id=r.id and p.cancelado_qa)
  and r.cantidad=i.cantidad and r.total_centavos=i.total_centavos
  and exists(select 1 from public.pagos p where p.reserva_id=r.id and p.estado='aprobado' and p.referencia_proveedor=i.orden_id and p.monto_centavos=i.total_centavos and p.verificado_en is not null)
 order by e.creado_en,e.id limit 1;
 if not found then
  return jsonb_build_object('ok',true,'ambiente','prueba','sin_pendientes',true);
 end if;
 return jsonb_build_object('ok',true,'ambiente','prueba','reserva_id',rid);
end $$;

-- Reemplazar funciones conserva sus permisos previos.
do $$ begin
 if has_function_privilege('anon','public.hila_manager_reembolso_preparar_qa(uuid,text)','EXECUTE') or has_function_privilege('authenticated','public.hila_aplicar_parcial_interno_qa(uuid,uuid)','EXECUTE') then raise exception 'Permisos inesperados'; end if;
end $$;
-- Prueba de regresión transaccional con compras QA existentes. No persiste ninguna devolución simulada.
-- Si no hay una compra multi-experiencia elegible, no habilitar el nuevo alcance.
do $$
declare r public.reservas; u uuid; orden text; ss uuid[]; nn integer[]; sub_ss uuid[]; sub_nn integer[];
 q jsonb; fullq jsonb; res jsonb; sid uuid; caso integer; esperado integer; neto bigint; resto_bruto bigint; resto_neto bigint; ajuste bigint; fecha date;
begin
 select v.* into r from public.reservas v
 where (public.hila_cancelacion_reserva_qa(v.id)).id is not null
 and (select count(*) from public.detalle_reserva d where d.reserva_id=v.id)>1
 and (select count(*) from public.pagos p where p.reserva_id=v.id)=1
 and (select count(*) from public.participantes p where p.reserva_id=v.id)=v.cantidad
 and not exists(select 1 from public.hila_reembolsos_qa f where f.reserva_id=v.id)
 and not exists(select 1 from public.hila_cupos_cancelados_qa k where k.reserva_id=v.id)
 and not exists(select 1 from public.participantes p where p.reserva_id=v.id and p.cancelado_qa)
 and not exists(select 1 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id where d.reserva_id=v.id and s.fecha_salida-(v.pagada_en at time zone 'America/Mexico_City')::date<15)
 order by v.cantidad desc,v.pagada_en desc limit 1;
 if r.id is null then raise exception 'Sin muestra QA elegible de varias experiencias; la migración no se instaló. No hagas pagos nuevos sin revisar.'; end if;
 select f.operador into u from public.hila_reembolsos_qa f limit 1;
 if u is null then raise exception 'No hay operador QA histórico para ejecutar la simulación'; end if;
 select i.orden_id into orden from public.intentos_checkout_qa i where i.id=r.id;
 select array_agg(d.salida_id order by d.salida_id) into ss from public.detalle_reserva d where d.reserva_id=r.id;
 select array_agg(p.numero order by p.numero) into nn from public.participantes p where p.reserva_id=r.id;
 fecha:=(r.pagada_en at time zone 'America/Mexico_City')::date;
 fullq:=public.hila_cancelacion_calcular_auto_qa(r.id,ss,nn,'hila','reembolso',fecha);
 if fullq->>'ok' is distinct from 'true' or (fullq->>'total_estimado_centavos')::integer is distinct from r.total_centavos then raise exception 'Compra QA de prueba no concilia'; end if;
 for caso in 1..3 loop
  if caso=3 and cardinality(nn)<2 then continue; end if;
  sub_ss:=case when caso=3 then ss else array[ss[1]] end;
  sub_nn:=case when caso=2 then nn else array[nn[1]] end;
  q:=public.hila_cancelacion_calcular_auto_qa(r.id,sub_ss,sub_nn,case when caso=2 then 'hila' else 'cliente' end,'reembolso',fecha);
  select coalesce(sum((l->>'pagado_centavos')::bigint),0) into neto from jsonb_array_elements(fullq->'lineas') l
  where (l->>'salida_id')::uuid=any(sub_ss) and (l->>'participante')::integer=any(sub_nn);
  ajuste:=0;
  if caso=1 then
   select coalesce(sum(d.precio_unitario_centavos),0) into resto_bruto from public.detalle_reserva d where d.reserva_id=r.id and not(d.salida_id=any(sub_ss));
   select coalesce(sum((l->>'pagado_centavos')::bigint),0) into resto_neto from jsonb_array_elements(fullq->'lineas') l
    where not((l->>'salida_id')::uuid=any(sub_ss)) and (l->>'participante')::integer=nn[1];
   ajuste:=greatest(0,resto_bruto-round(resto_bruto*(case cardinality(ss)-1 when 2 then 5 when 3 then 8 else 0 end)/100.0)-resto_neto);
  end if;
  esperado:=greatest(0,neto-ajuste)::integer;
  if q->>'ok' is distinct from 'true' or (q->>'total_estimado_centavos')::integer is distinct from esperado or (q->>'lugares_afectados')::integer is distinct from cardinality(sub_ss)*cardinality(sub_nn) or esperado<=0 or esperado>=r.total_centavos then raise exception 'Importe o alcance incorrecto en caso QA %',caso; end if;
  begin
   -- Todo lo que sigue se deshace incluso si el caso es correcto. Ninguna llamada de red.
   update public.hila_cancelaciones_qa set estado='descartada',descartada_en=clock_timestamp(),descartada_por=u where reserva_id=r.id and estado='pendiente_revision';
   sid:=gen_random_uuid();
   insert into public.hila_cancelaciones_qa(id,reserva_id,operador,solicitud,estimacion)
   values(sid,r.id,u,jsonb_build_object('salidas',to_jsonb(sub_ss),'numeros',to_jsonb(sub_nn),'motivo',case when caso=2 then 'hila' else 'cliente' end,'solucion','reembolso','fecha_aviso',fecha),q);
   insert into public.hila_reembolsos_qa(solicitud_id,reserva_id,orden_id,importe_centavos,operador,tipo,precio_reserva_centavos,estado,referencia_reembolso,confirmado_en,pagado_mp_centavos,mensualidades_mp,transaccion_mp_id,reembolso_mp_centavos)
   values(sid,r.id,orden,esperado,u,'parcial',r.total_centavos,'confirmado','REFQASIM'||upper(replace(sid::text,'-','')),clock_timestamp(),r.total_centavos,1,'PAYQASIM'||upper(replace(sid::text,'-','')),esperado);
   res:=public.hila_aplicar_parcial_interno_qa(sid,u);
   if res->>'ok' is distinct from 'true' or (res->>'lugares_liberados')::integer is distinct from cardinality(sub_ss)*cardinality(sub_nn) then raise exception 'Aplicación QA incorrecta %: %',caso,res->>'error'; end if;
   if exists(select 1 from public.hila_cupos_cancelados_qa k where k.reserva_id=r.id and (not(k.salida_id=any(sub_ss)) or not(k.numero=any(sub_nn))))
   or (select count(*) from public.hila_cupos_cancelados_qa k where k.reserva_id=r.id)<>cardinality(sub_ss)*cardinality(sub_nn)
   or (select count(*) from public.participantes p where p.reserva_id=r.id and p.cancelado_qa)<>(case when caso=3 then cardinality(sub_nn) else 0 end)
   or not exists(select 1 from public.reservas v where v.id=r.id and v.estado='pagada' and v.total_centavos=r.total_centavos)
   or not exists(select 1 from public.pagos p where p.reserva_id=r.id and p.estado='aprobado' and p.monto_centavos=r.total_centavos)
   then raise exception 'Inventario, participantes o pago incorrectos en caso QA %',caso; end if;
   res:=public.hila_aplicar_parcial_interno_qa(sid,u);
   if res->>'reintento' is distinct from 'true' or (select count(*) from public.hila_cupos_cancelados_qa k where k.reserva_id=r.id)<>cardinality(sub_ss)*cardinality(sub_nn) then raise exception 'Idempotencia QA incorrecta %',caso; end if;
   raise exception using errcode='H2701',message='Caso correcto, revertir datos simulados';
  exception when sqlstate 'H2701' then null;
  end;
  if exists(select 1 from public.hila_reembolsos_qa f where f.reserva_id=r.id) or exists(select 1 from public.hila_cupos_cancelados_qa k where k.reserva_id=r.id) then raise exception 'La simulación no se revirtió'; end if;
 end loop;
end $$;

commit;
select 'Cancelación por experiencia QA instalada. Simulaciones revertidas. Sin dinero real.' as resultado,(select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
