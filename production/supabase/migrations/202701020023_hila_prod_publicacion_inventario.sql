-- HILA PROD 023: publicación de salidas con inventario comercial activo.
-- No cierra ni abre ninguna salida existente al instalar; el Manager publica
-- exclusivamente la revisión que el operador confirma. Sin llamadas externas.
begin;

do $preflight$
declare actual text;
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion')
 or to_regprocedure('public.hila_preparar_checkout_prod(uuid,uuid[],integer,text,text,integer)') is null
 or to_regprocedure('public.hila_ocupacion(uuid)') is null then
  raise exception 'Instalar únicamente en Hila-prod con checkout e inventario instalados';
 end if;
 select pg_get_functiondef('public.hila_manager_publicar_plan(uuid,integer)'::regprocedure) into actual;
 if position('Publicación bloqueada hasta instalar gestión de inventario comercial' in actual)=0
 and position('HILA PROD 023: publicar con bloqueo de inventario' in actual)=0 then
  raise exception 'La función instalada difiere de las versiones auditadas; revisar antes de reemplazar';
 end if;
end $preflight$;

create or replace function public.hila_manager_publicar_plan(p_id uuid,p_revision integer)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
 u uuid; p public.hila_plan_salidas%rowtype; a public.salidas%rowtype;
 n public.salidas%rowtype; sid uuid; existe boolean; con_historial boolean;
 ocupados bigint; abierta boolean;
begin
 -- HILA PROD 023: publicar con bloqueo de inventario
 u:=public.hila_manager_autorizar();
 if current_setting('transaction_isolation')<>'read committed' then
  raise exception 'Publicación requiere READ COMMITTED';
 end if;
 -- Mismo orden de bloqueos de configuración e inventario que el checkout.
 perform 1 from public.hila_configuracion where id and ambiente='produccion' for share;
 if not found then return jsonb_build_object('ok',false,'error','Configuración de producción no disponible.'); end if;
 select * into p from public.hila_plan_salidas where id=p_id for update;
 if not found or p.revision is distinct from p_revision then
  return jsonb_build_object('ok',false,'error','El borrador cambió. Actualiza.');
 end if;
 abierta:=p.estado_plan='abierta';
 if abierta and p.fecha_salida<(clock_timestamp() at time zone 'America/Mexico_City')::date then
  return jsonb_build_object('ok',false,'error','No se puede publicar una fecha pasada.');
 end if;
 sid:=coalesce(p.salida_base_id,p.id);
 select * into a from public.salidas where id=sid for update;
 existe:=found;
 if (p.salida_base_id is not null and not existe)
 or (existe and a.experiencia_id is distinct from p.experiencia_id) then
  return jsonb_build_object('ok',false,'error','Salida original inválida.');
 end if;
 if existe and a.revision_publicada=p.revision and a.fecha_salida=p.fecha_salida
 and a.fecha_regreso=p.fecha_regreso and a.precio_centavos=p.precio_centavos
 and a.capacidad=p.capacidad and a.estado_publicacion=p.estado_plan and a.venta_habilitada=abierta then
  return jsonb_build_object('ok',true,'ambiente','produccion','revision',p.revision,'salida_id',sid,'reintento',true);
 end if;
 -- El checkout toma este mismo bloqueo antes de calcular y reservar cupo.
 -- Nunca se altera la fecha ni el precio de una salida con historial.
 con_historial:=exists(select 1 from public.detalle_reserva where salida_id=sid);
 if existe and con_historial and
  (a.fecha_salida is distinct from p.fecha_salida or a.fecha_regreso is distinct from p.fecha_regreso
   or a.precio_centavos is distinct from p.precio_centavos) then
  return jsonb_build_object('ok',false,'error','Esta salida tiene historial. Conserva las fechas y el precio; puedes cerrar o reabrir el catálogo y ajustar cupo sin reducirlo por debajo de lo ocupado.');
 end if;
 ocupados:=public.hila_ocupacion(sid);
 if p.capacidad<ocupados then
  return jsonb_build_object('ok',false,'error','El cupo previsto es menor que los lugares pagados y apartados.');
 end if;
 if existe then
  update public.salidas set fecha_salida=p.fecha_salida,fecha_regreso=p.fecha_regreso,
   precio_centavos=p.precio_centavos,capacidad=p.capacidad,estado_publicacion=p.estado_plan,
   revision_publicada=p.revision,venta_habilitada=abierta where id=sid returning * into n;
 else
  insert into public.salidas(id,experiencia_id,fecha_salida,fecha_regreso,precio_centavos,capacidad,estado_publicacion,revision_publicada,venta_habilitada)
  values(sid,p.experiencia_id,p.fecha_salida,p.fecha_regreso,p.precio_centavos,p.capacidad,p.estado_plan,p.revision,abierta)
  returning * into n;
 end if;
 insert into public.hila_plan_auditoria(plan_id,usuario_id,cambio)
 values(p.id,u,jsonb_build_object('accion','publicar','anterior',case when existe then to_jsonb(a) else null end,'nuevo',to_jsonb(n)));
 return jsonb_build_object('ok',true,'ambiente','produccion','revision',p.revision,'salida_id',sid);
exception when unique_violation then
 return jsonb_build_object('ok',false,'error','Ya existe una salida en esa fecha.');
end $fn$;
revoke all on function public.hila_manager_publicar_plan(uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_publicar_plan(uuid,integer) to authenticated;

-- Regresión transaccional: datos sintéticos revertidos antes del commit.
-- No llama a Mercado Pago, Resend ni otras funciones externas.
do $regresion$
declare
 u uuid; fecha date; p uuid; v uuid; i uuid:=gen_random_uuid(); intento_cerrado uuid:=gen_random_uuid(); rid uuid;
 x jsonb; antes jsonb; config_original jsonb;
begin
 select to_jsonb(c) into config_original from public.hila_configuracion c where id;
 begin
  select usuario_id into u from public.hila_manager_usuarios where activo order by usuario_id limit 1;
  if u is null then raise exception 'Operador autorizado requerido para regresión'; end if;
  perform set_config('request.jwt.claim.sub',u::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
  select d::date into fecha from generate_series(((clock_timestamp() at time zone 'America/Mexico_City')::date+365)::timestamp,((clock_timestamp() at time zone 'America/Mexico_City')::date+730)::timestamp,interval '1 day') d
   where not exists(select 1 from public.salidas s where s.experiencia_id='kay' and s.fecha_salida=d::date)
   and not exists(select 1 from public.hila_plan_salidas s where s.experiencia_id='kay' and s.fecha_salida=d::date)
   order by d limit 1;
  if fecha is null then raise exception 'No hay fecha de regresión libre'; end if;
  update public.hila_configuracion set ventas_habilitadas=true where id;
  x:=public.hila_manager_guardar_salida(null,0,null,'kay',fecha,fecha,2000,3,'abierta');
  if x->>'ok' is distinct from 'true' then raise exception 'Guardar nueva fecha: %',x; end if;
  p:=(x->>'plan_id')::uuid;
  x:=public.hila_manager_publicar_plan(p,1);
  v:=(x->>'salida_id')::uuid;
  if x->>'ok' is distinct from 'true' or not exists(select 1 from public.salidas where id=v and venta_habilitada and estado_publicacion='abierta') then
   raise exception 'Publicación abierta incorrecta: %',x;
  end if;
  x:=public.hila_preparar_checkout_prod(i,array[v],2,'Regresion inventario','auditoria@example.invalid',4000);
  if x->>'ok' is distinct from 'true' then raise exception 'Apartado de regresión: %',x; end if;
  rid:=(x->>'reserva_id')::uuid;
  select to_jsonb(r) into antes from public.reservas r where id=rid;
  x:=public.hila_manager_guardar_salida(p,1,null,'kay',fecha,fecha,2000,3,'cerrada');
  if x->>'ok' is distinct from 'true' then raise exception 'Guardar cierre: %',x; end if;
  x:=public.hila_manager_publicar_plan(p,2);
  if x->>'ok' is distinct from 'true' or not exists(select 1 from public.salidas where id=v and not venta_habilitada and estado_publicacion='cerrada')
   or exists(select 1 from public.hila_catalogo_datos() where salida_id=v)
   or public.hila_ocupacion(v)<>2
   or (select to_jsonb(r) from public.reservas r where id=rid) is distinct from antes then
   raise exception 'Cierre incorrecto o reserva modificada: %',x;
  end if;
  x:=public.hila_preparar_checkout_prod(intento_cerrado,array[v],1,'Regresion cierre','auditoria@example.invalid',2000);
  if x->>'ok' is distinct from 'false' or exists(select 1 from public.hila_checkout_intentos where id=intento_cerrado) then
   raise exception 'Una salida cerrada aceptó un apartado nuevo';
  end if;
  if public.hila_manager_publicar_plan(p,2)->>'reintento' is distinct from 'true'
   or public.hila_manager_publicar_plan(p,1)->>'ok' is distinct from 'false' then
   raise exception 'Reintento o revisión anterior incorrectos';
  end if;
  x:=public.hila_manager_guardar_salida(p,2,null,'kay',fecha,fecha,3000,3,'abierta');
  if x->>'ok' is distinct from 'true' or public.hila_manager_publicar_plan(p,3)->>'ok' is distinct from 'false' then
   raise exception 'Cambio de precio con historial no bloqueado';
  end if;
  x:=public.hila_manager_guardar_salida(p,3,null,'kay',fecha,fecha,2000,1,'abierta');
  if x->>'ok' is distinct from 'true' or public.hila_manager_publicar_plan(p,4)->>'ok' is distinct from 'false' then
   raise exception 'Reducción de capacidad por debajo de lo ocupado no bloqueada';
  end if;
  x:=public.hila_manager_guardar_salida(p,4,null,'kay',fecha,fecha,2000,3,'abierta');
  if x->>'ok' is distinct from 'true' then raise exception 'Guardar reapertura: %',x; end if;
  x:=public.hila_manager_publicar_plan(p,5);
  if x->>'ok' is distinct from 'true' or not exists(select 1 from public.salidas where id=v and venta_habilitada and estado_publicacion='abierta' and capacidad=3)
   or public.hila_ocupacion(v)<>2 or (select to_jsonb(r) from public.reservas r where id=rid) is distinct from antes then
   raise exception 'Reapertura incorrecta: %',x;
  end if;
  raise exception using errcode='PZ023',message='ROLLBACK_REGRESION_023';
 exception when sqlstate 'PZ023' then
  if sqlerrm<>'ROLLBACK_REGRESION_023' then raise; end if;
 end;
 if exists(select 1 from public.salidas where id=v) or exists(select 1 from public.hila_plan_salidas where id=p)
  or exists(select 1 from public.hila_checkout_intentos where id in(i,intento_cerrado)) or exists(select 1 from public.reservas where id=rid)
  or (select to_jsonb(c) from public.hila_configuracion c where id) is distinct from config_original then
  raise exception 'Regresión no revertida';
 end if;
 if has_function_privilege('anon','public.hila_manager_publicar_plan(uuid,integer)','EXECUTE')
 or has_function_privilege('service_role','public.hila_manager_publicar_plan(uuid,integer)','EXECUTE')
 or not has_function_privilege('authenticated','public.hila_manager_publicar_plan(uuid,integer)','EXECUTE') then
  raise exception 'Permisos incorrectos';
 end if;
end $regresion$;
commit;

select 'HILA PROD: publicación y cierre con inventario verificados' as resultado,
 (select ventas_habilitadas from public.hila_configuracion where id) as ventas_habilitadas,
 (select count(*) from public.salidas where venta_habilitada) as salidas_habilitadas;
