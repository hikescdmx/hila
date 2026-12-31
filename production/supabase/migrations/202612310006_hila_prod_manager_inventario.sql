-- HILA PROD 006: apartados terminales y lecturas del Manager.
-- No inicia cobros ni reembolsos. Mantiene ventas cerradas.
begin;
do $preflight$
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and not ventas_habilitadas)
 or exists(select 1 from public.reservas) or exists(select 1 from public.pagos)
 or to_regprocedure('public.hila_confirmar_pago_prod(uuid,text,text,text,integer,bigint,integer,boolean)') is null
 or not exists(select 1 from public.hila_manager_usuarios where activo)
 then raise exception 'Instalar 006 despues de 005, sin reservas, con administrador activo y ventas cerradas'; end if;
end $preflight$;

alter table public.hila_checkout_intentos
 add column estado_terminal_mp text check(estado_terminal_mp is null or estado_terminal_mp in ('canceled','expired')),
 add column liberado_en timestamptz,
 add constraint hila_intento_liberado_evidencia check((estado='liberado')=(estado_terminal_mp is not null and liberado_en is not null));

-- Sólo el backend de confianza podrá invocarla DESPUÉS de GET de la orden
-- terminal con todas las transacciones sin cobro y sin reembolso/contracargo.
-- Un reloj vencido, abandono del navegador o evento aislado no libera nada.
create function public.hila_liberar_checkout_prod(
 p_intento_id uuid,p_orden_id text,p_referencia text,p_monto_centavos integer,p_estado_terminal text
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare i public.hila_checkout_intentos%rowtype; r public.reservas%rowtype;
begin
 if p_estado_terminal is null or p_estado_terminal not in ('canceled','expired') or p_orden_id is null
 or p_orden_id !~ '^ORD[A-Z0-9]{1,64}$' or p_orden_id like 'ORDTST%' then
  return jsonb_build_object('ok',false,'error','Estado terminal no comprobable.');
 end if;
 select * into i from public.hila_checkout_intentos where id=p_intento_id for update;
 if not found then return jsonb_build_object('ok',false,'error','Intento inexistente.'); end if;
 select * into strict r from public.reservas where id=i.reserva_id for update;
 if i.orden_id is distinct from p_orden_id or i.referencia_externa is distinct from p_referencia
 or r.total_centavos is distinct from p_monto_centavos then return jsonb_build_object('ok',false,'error','Orden no coincide.'); end if;
 if exists(select 1 from public.pagos where reserva_id=r.id) or exists(select 1 from public.participantes where reserva_id=r.id)
 or exists(select 1 from public.hila_lugares where reserva_id=r.id) then
  return jsonb_build_object('ok',false,'error','Existe actividad de pago o registro; no liberar.');
 end if;
 if i.estado='liberado' then
  if i.estado_terminal_mp is distinct from p_estado_terminal or r.estado is distinct from
   case p_estado_terminal when 'expired' then 'expirada' else 'cancelada' end
  then return jsonb_build_object('ok',false,'error','Estado terminal contradictorio.'); end if;
  return jsonb_build_object('ok',true,'reintento',true,'lugares_liberados',0);
 end if;
 if i.estado<>'orden_creada' or r.estado<>'pendiente' then return jsonb_build_object('ok',false,'error','Estado no liberable.'); end if;
 perform 1 from public.salidas where id=any(i.salidas) order by id for update;
 update public.reservas set estado=case p_estado_terminal when 'expired' then 'expirada' else 'cancelada' end where id=r.id;
 update public.hila_checkout_intentos set estado='liberado',estado_terminal_mp=p_estado_terminal,liberado_en=clock_timestamp(),actualizado_en=clock_timestamp() where id=i.id;
 return jsonb_build_object('ok',true,'reintento',false,'lugares_liberados',r.cantidad*cardinality(i.salidas));
end $fn$;

-- Lectura del inventario: pagados y apartados se cuentan por separado
-- en el panel; el catálogo público sigue usando ocupación total.
create function public.hila_apartados_pendientes_prod(p_salida uuid)
returns bigint language sql stable security definer set search_path='' as $fn$
 select coalesce(sum(d.cantidad),0)::bigint from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id
 where d.salida_id=p_salida and r.estado='pendiente';
$fn$;

create or replace function public.hila_manager_publicaciones()
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare datos jsonb;
begin
 perform public.hila_manager_autorizar();
 select coalesce(jsonb_agg(jsonb_build_object('plan_id',p.id,'salida_base_id',p.salida_base_id,'experiencia_id',s.experiencia_id,
 'fecha_salida',s.fecha_salida,'fecha_regreso',s.fecha_regreso,'precio_centavos',s.precio_centavos,'capacidad',s.capacidad,
 'estado_plan',s.estado_publicacion,'revision',s.revision_publicada,
 'reservados',greatest(0,public.hila_ocupacion(s.id)-public.hila_apartados_pendientes_prod(s.id)),
 'apartados_checkout',public.hila_apartados_pendientes_prod(s.id))
 order by s.fecha_salida,s.id),'[]'::jsonb) into datos
 from public.hila_plan_salidas p join public.salidas s on s.id=coalesce(p.salida_base_id,p.id);
 return jsonb_build_object('ok',true,'ambiente','produccion','publicaciones',datos);
end $fn$;

-- Muestra compras confirmadas desde el backend de pagos, no órdenes pendientes.
-- Esta lectura se ampliará con el registro de devoluciones antes de abrir ventas.
create or replace function public.hila_manager_panel()
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare filas jsonb; metricas jsonb;
begin
 perform public.hila_manager_autorizar();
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

create function public.hila_manager_asistencia_prod(p_reserva_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare r public.reservas%rowtype; salidas jsonb; personas jsonb;
begin
 perform public.hila_manager_autorizar();
 select * into r from public.reservas where id=p_reserva_id and estado='pagada';
 if not found then return jsonb_build_object('ok',false,'error','Reserva no disponible.'); end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'nombre',e.nombre,'fecha',s.fecha_salida,'precio_centavos',d.precio_unitario_centavos) order by s.fecha_salida,s.id),'[]'::jsonb) into salidas
 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id where d.reserva_id=r.id;
 select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'numero',p.numero,'estado',case when not exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo') then 'cancelado' else p.estado end,
 'nombre_completo',case when p.estado='completado' then nullif(btrim(concat_ws(' ',p.nombre,p.apellido)),'') else null end,
 'registro_completo',p.estado='completado','ficha_disponible',false,
 'salidas_canceladas',array(select l.salida_id from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='cancelado' order by l.salida_id)) order by p.numero),'[]'::jsonb) into personas
 from public.participantes p where p.reserva_id=r.id;
 if jsonb_array_length(personas)<>r.cantidad or jsonb_array_length(salidas)=0 or
 (select count(*) from public.hila_lugares where reserva_id=r.id)<>r.cantidad*jsonb_array_length(salidas)
 then return jsonb_build_object('ok',false,'error','Asignaciones pendientes de revision.'); end if;
 return jsonb_build_object('ok',true,'ambiente','produccion','estado_reserva',r.estado,'cancelacion_por_experiencia',true,
 'salidas',salidas,'participantes',personas,'casos','[]'::jsonb);
end $fn$;

revoke all on function public.hila_liberar_checkout_prod(uuid,text,text,integer,text),public.hila_apartados_pendientes_prod(uuid),
 public.hila_manager_panel(),public.hila_manager_publicaciones(),public.hila_manager_asistencia_prod(uuid) from public,anon,authenticated,service_role;
grant execute on function public.hila_liberar_checkout_prod(uuid,text,text,integer,text) to service_role;
grant execute on function public.hila_manager_panel(),public.hila_manager_publicaciones(),public.hila_manager_asistencia_prod(uuid) to authenticated;

do $regresion$
declare v uuid; c uuid; fecha date; u uuid; i uuid:=gen_random_uuid(); j uuid:=gen_random_uuid(); r uuid; ref text; o text; pay text; ref2 text; o2 text; x jsonb; marca text;
begin
 if has_function_privilege('anon','public.hila_liberar_checkout_prod(uuid,text,text,integer,text)','EXECUTE')
 or has_function_privilege('authenticated','public.hila_liberar_checkout_prod(uuid,text,text,integer,text)','EXECUTE')
 or not has_function_privilege('service_role','public.hila_liberar_checkout_prod(uuid,text,text,integer,text)','EXECUTE')
 or has_function_privilege('anon','public.hila_manager_asistencia_prod(uuid)','EXECUTE')
 or not has_function_privilege('authenticated','public.hila_manager_asistencia_prod(uuid)','EXECUTE')
 then raise exception 'Permisos incorrectos'; end if;
 begin
  select usuario_id into u from public.hila_manager_usuarios where activo limit 1;
  perform set_config('request.jwt.claim.sub',u::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
  select d::date into fecha from generate_series(
   ((clock_timestamp() at time zone 'America/Mexico_City')::date+365)::timestamp,
   ((clock_timestamp() at time zone 'America/Mexico_City')::date+730)::timestamp,interval '1 day') d
  where not exists(select 1 from public.salidas s where s.experiencia_id in ('vf','col') and s.fecha_salida=d::date) order by d limit 1;
  if fecha is null then raise exception 'Sin fecha para regresion'; end if;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,capacidad,precio_centavos,estado_publicacion,venta_habilitada)
   values('vf',fecha,fecha,3,580000,'abierta',true) returning id into v;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,capacidad,precio_centavos,estado_publicacion,venta_habilitada)
   values('col',fecha,fecha,3,510000,'abierta',true) returning id into c;
  update public.hila_configuracion set ventas_habilitadas=true where id;
  x:=public.hila_preparar_checkout_prod(i,array[v,c],2,'Organizador QA','test@example.invalid',2071000);
  if x->>'ok' is distinct from 'true' then raise exception 'Preparación falló'; end if;
  r:=(x->>'reserva_id')::uuid;ref:=x->>'referencia_externa';o:='ORDREG'||upper(replace(i::text,'-',''));pay:='PAYREG'||upper(replace(i::text,'-',''));
  x:=public.hila_asociar_orden_prod(i,o,ref,2071000);if x->>'ok' is distinct from 'true' then raise exception 'Vínculo falló'; end if;
  x:=public.hila_confirmar_pago_prod(i,o,pay,ref,2071000,2071000,1,true);if x->>'ok' is distinct from 'true' then raise exception 'Pago falló'; end if;
  x:=public.hila_preparar_checkout_prod(j,array[v,c],1,'Segundo QA','test2@example.invalid',1035500);
  if x->>'ok' is distinct from 'true' then raise exception 'Segundo apartado falló'; end if;
  ref2:=x->>'referencia_externa';o2:='ORDREG'||upper(replace(j::text,'-',''));
  x:=public.hila_asociar_orden_prod(j,o2,ref2,1035500);if x->>'ok' is distinct from 'true' then raise exception 'Segundo vínculo falló'; end if;
  if public.hila_ocupacion(v)<>3 or public.hila_apartados_pendientes_prod(v)<>1 then raise exception 'Ocupacion inicial incorrecta'; end if;
  x:=public.hila_manager_panel();
  if jsonb_array_length(x->'reservas')<>1 or x#>>'{metricas,reservas}' is distinct from '1'
  or x#>>'{metricas,total_centavos}' is distinct from '2071000' or x#>>'{metricas,lugares}' is distinct from '2'
  or x#>>'{metricas,apartados_pendientes}' is distinct from '1' then raise exception 'Panel incorrecto: %',x; end if;
  x:=public.hila_manager_asistencia_prod(r);
  if jsonb_array_length(x->'salidas')<>2 or jsonb_array_length(x->'participantes')<>2 then raise exception 'Asistencia incorrecta'; end if;
  x:=public.hila_liberar_checkout_prod(i,o,ref,2071000,'canceled');
  if x->>'ok' is distinct from 'false' then raise exception 'Se liberó un pago confirmado'; end if;
  x:=public.hila_liberar_checkout_prod(j,o2,ref2,1035500,'processing');
  if x->>'ok' is distinct from 'false' then raise exception 'Se liberó un pago incierto'; end if;
  x:=public.hila_liberar_checkout_prod(j,o2,ref2,1035500,'expired');
  if x->>'ok' is distinct from 'true' or x->>'lugares_liberados' is distinct from '2'
  or public.hila_ocupacion(v)<>2 or public.hila_ocupacion(c)<>2 or public.hila_apartados_pendientes_prod(v)<>0 then raise exception 'Liberación terminal incorrecta'; end if;
  x:=public.hila_liberar_checkout_prod(j,o2,ref2,1035500,'expired');
  if x->>'reintento' is distinct from 'true' or x->>'lugares_liberados' is distinct from '0' then raise exception 'Doble liberación'; end if;
  x:=public.hila_confirmar_pago_prod(j,o2,'PAYREG'||upper(replace(j::text,'-','')),ref2,1035500,1035500,1,true);
  if x->>'ok' is distinct from 'false' then raise exception 'Pago tardío aplicado a apartado liberado'; end if;
  raise exception using errcode='PZ006',message='ROLLBACK_REGRESION_006';
 exception when sqlstate 'PZ006' then
  get stacked diagnostics marca=message_text;
  if marca<>'ROLLBACK_REGRESION_006' then raise; end if;
 end;
 if exists(select 1 from public.hila_configuracion where ventas_habilitadas)
 or exists(select 1 from public.reservas) or exists(select 1 from public.pagos) or exists(select 1 from public.hila_checkout_intentos)
 or exists(select 1 from public.participantes) or exists(select 1 from public.hila_lugares) then raise exception 'No se revirtió la regresion'; end if;
end $regresion$;

commit;
select 'HILA PROD: Manager comercial e inventario instalados; regresion OK' as resultado,
 (select ventas_habilitadas from public.hila_configuracion where id) as ventas_habilitadas,
 (select count(*) from public.reservas) as reservas,
 (select count(*) from public.pagos) as pagos,
 (select count(*) from public.hila_checkout_intentos) as intentos;
