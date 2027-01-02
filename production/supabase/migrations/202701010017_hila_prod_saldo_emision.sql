-- HILA PROD 017 | Emision atomica de saldo, AUN CERRADA.
-- Instala el backend interno sin conceder acceso a Manager, Edge ni clientes.
-- No activa emision o canje. Las compras y cancelaciones existentes conservan sus RPC.
begin;
do $preflight$
declare nm text; n integer;
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and not ventas_habilitadas)
 or to_regprocedure('public.hila_saldo_emitir_interno_prod(uuid)') is null
 then raise exception 'Requiere HILA PROD 015 y ventas cerradas'; end if;
 select count(*),min(conname) into n,nm from pg_constraint where conrelid='public.hila_cancelaciones_prod'::regclass and contype='c'
 and pg_get_constraintdef(oid) like '%referencia_reembolso%' and pg_get_constraintdef(oid) like '%importe_mp_centavos%';
 if n<>1 then raise exception 'Restriccion de cancelaciones inesperada'; end if;
 execute format('alter table public.hila_cancelaciones_prod drop constraint %I',nm);
end $preflight$;
alter table public.hila_configuracion add column saldos_habilitados boolean not null default false;
alter table public.hila_cancelaciones_prod add constraint hila_cancelacion_fuente_liquidacion_prod check(
 estado<>'aplicado' or (
 case when solicitud->>'solucion'='saldo' then importe_centavos>0 and referencia_reembolso is null and importe_mp_centavos=0
 else (importe_centavos=0 and referencia_reembolso is null and importe_mp_centavos=0)
 or (importe_centavos>0 and referencia_reembolso is not null and importe_mp_centavos>=importe_centavos)
 end
 ));
-- Funciones privadas; el orquestador futuro verificará Mercado Pago y reclamará el caso
-- antes de aplicar. Nunca llamar al endpoint de reembolso para una emision de saldo.
create or replace function public.hila_saldo_emision_preparar_interno_prod(p_reserva_id uuid,p_salidas uuid[],p_numeros integer[],p_motivo text,p_fecha date,p_id uuid,p_total_esperado integer,p_fecha_calculo date,p_comision integer,p_evidencia text,p_solucion text)
returns jsonb language plpgsql set search_path='' as $fn$
declare u uuid; r public.reservas%rowtype; q jsonb; i public.hila_checkout_intentos%rowtype; p public.pagos%rowtype; c public.hila_cancelaciones_prod%rowtype; sol jsonb;
begin
 u:=public.hila_cancelacion_autorizar_prod();
 if p_id is null or p_solucion is distinct from 'saldo' or p_motivo is distinct from 'cliente' or p_comision is not null or p_evidencia is not null then return jsonb_build_object('ok',false,'error','Solicitud de saldo invalida.'); end if;
 if not exists(select 1 from public.hila_configuracion where id and saldos_habilitados) then return jsonb_build_object('ok',false,'error','Saldo HILA no habilitado.'); end if;
 if not exists(select 1 from public.hila_configuracion where id and politica_cancelacion_prod='comision_real' and reembolsos_habilitados)
 then return jsonb_build_object('ok',false,'error','Politica comercial o cancelaciones no habilitadas.'); end if;
 select * into r from public.reservas where id=p_reserva_id for update;
 if not found then return jsonb_build_object('ok',false,'error','Reserva inexistente.'); end if;
 sol:=jsonb_build_object('salidas',p_salidas,'numeros',p_numeros,'motivo',p_motivo,'solucion',p_solucion,'fecha_aviso',p_fecha);
 if p_id is not null then
 select * into c from public.hila_cancelaciones_prod where id=p_id;
 if found then
 if c.reserva_id=r.id and c.solicitud=sol and c.importe_centavos=p_total_esperado and c.estado<>'descartado' then return jsonb_build_object('ok',true,'ambiente','produccion','id',c.id,'estado',c.estado); end if;
 return jsonb_build_object('ok',false,'error','Identificador ya utilizado.'); end if;
 end if;
 q:=public.hila_cancelacion_cotizar_interno_prod(r.id,p_salidas,p_numeros,p_motivo,p_fecha,p_comision,p_evidencia,p_solucion);
 if q->>'ok' is distinct from 'true' or p_id is null then return q; end if;
 if (q->>'total_estimado_centavos')::integer<=0 then return jsonb_build_object('ok',false,'error','No hay saldo a emitir tras aplicar la politica.'); end if;
 if (q->>'total_estimado_centavos')::integer is distinct from p_total_esperado or (q->>'fecha_calculo')::date is distinct from p_fecha_calculo then return jsonb_build_object('ok',false,'error','La estimacion cambio; calcula otra vez.'); end if;
 select * into strict i from public.hila_checkout_intentos where reserva_id=r.id and estado='confirmado';
 select * into strict p from public.pagos where reserva_id=r.id and estado='aprobado' and orden_proveedor=i.orden_id and monto_centavos=r.total_centavos;
 if p.pagado_cliente_centavos is null or p.pagado_cliente_centavos<r.total_centavos or p.pagado_cliente_centavos>2147483647 then raise exception 'Total financiado no disponible'; end if;
 if q->>'comision_original_centavos' is not null then
 insert into public.hila_comisiones_cancelacion_prod(reserva_id,importe_centavos,evidencia,operador_id) values(r.id,(q->>'comision_original_centavos')::integer,q->>'comision_evidencia',u) on conflict(reserva_id) do nothing;
 end if;
 insert into public.hila_cancelaciones_prod(id,reserva_id,operador_id,orden_id,pago_id,referencia_externa,solicitud,estimacion,importe_centavos,precio_original_centavos,pagado_cliente_centavos,mensualidades)
 values(p_id,r.id,u,i.orden_id,p.referencia_proveedor,i.referencia_externa,sol,q,p_total_esperado,r.total_centavos,p.pagado_cliente_centavos,p.mensualidades);
 return jsonb_build_object('ok',true,'ambiente','produccion','id',p_id,'estado','preparado');
end $fn$;


create or replace function public.hila_saldo_emision_aplicar_interno_prod(p_id uuid)
returns jsonb language plpgsql set search_path='' as $fn$
declare c public.hila_cancelaciones_prod%rowtype; r public.reservas%rowtype; n integer; devuelto bigint; emitido jsonb;
begin
 select * into c from public.hila_cancelaciones_prod where id=p_id;
 if not found then raise exception 'Caso inexistente'; end if;
 select * into strict r from public.reservas where id=c.reserva_id for update;
 select * into strict c from public.hila_cancelaciones_prod where id=p_id for update;
 if c.solicitud->>'solucion' is distinct from 'saldo' or c.importe_centavos<=0 then raise exception 'Caso no elegible para saldo'; end if;
 if not exists(select 1 from public.hila_configuracion where id and saldos_habilitados) then raise exception 'Emision cerrada'; end if;
 if c.estado='aplicado' then
  if c.referencia_reembolso is not null or c.importe_mp_centavos is distinct from 0 then raise exception 'Conciliacion diferente'; end if;
  return public.hila_saldo_emitir_interno_prod(c.id);
 end if;
 if c.estado<>'solicitado' or r.estado<>'pagada' or r.total_centavos<>c.precio_original_centavos then raise exception 'Estado incompatible'; end if;
 perform 1 from public.salidas where id in (select salida_id from public.detalle_reserva where reserva_id=r.id) order by id for update;
 select coalesce(sum(importe_centavos),0) into devuelto from public.hila_cancelaciones_prod where reserva_id=r.id and estado='aplicado';
 if devuelto is distinct from (c.estimacion->>'devuelto_previo_centavos')::bigint or devuelto+c.importe_centavos>r.total_centavos then raise exception 'Saldo incompatible'; end if;
 update public.hila_lugares l set estado='cancelado',cancelado_en=clock_timestamp() where l.reserva_id=r.id and l.estado='activo'
 and exists(select 1 from jsonb_array_elements(c.estimacion->'lineas') x where l.salida_id=(x->>'salida_id')::uuid and l.numero=(x->>'participante')::integer);
 get diagnostics n=row_count;
 if n<>(c.estimacion->>'lugares_afectados')::integer or n<=0 then raise exception 'Inventario no concilia'; end if;
 if not exists(select 1 from public.hila_lugares where reserva_id=r.id and estado='activo') then
 update public.reservas set estado='cancelada' where id=r.id;
 end if;
 -- Un crédito no es un reembolso de Mercado Pago. El pago original conserva su estado.
 -- Cancel pending obsolete mail; accepted mail remains as audit history.
 update public.hila_correos_prod q set estado='cancelado',finalizado_en=clock_timestamp() where q.reserva_id=r.id and q.estado='pendiente'
 and (q.tipo='grupo_listo' or not exists(select 1 from public.hila_lugares where reserva_id=r.id and estado='activo')
 or (q.tipo='registro_individual' and not exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=q.numero and l.estado='activo')));
 update public.hila_cancelaciones_prod set estado='aplicado',aplicado_en=clock_timestamp(),referencia_reembolso=null,importe_mp_centavos=0 where id=c.id;
 emitido:=public.hila_saldo_emitir_interno_prod(c.id);
 return emitido||jsonb_build_object('ambiente','produccion','estado','aplicado','lugares_liberados',n);
end $fn$;


revoke all on function public.hila_saldo_emision_preparar_interno_prod(uuid,uuid[],integer[],text,date,uuid,integer,date,integer,text,text),public.hila_saldo_emision_aplicar_interno_prod(uuid) from public,anon,authenticated,service_role;

-- Regresión transaccional: compras y códigos exclusivamente sintéticos, sin proveedor.
-- Incluye emisión 5800, retención 4000, consumo, remanente 1800, reintentos y liberación.
do $regresion$
declare fecha date; v uuid; i uuid; j uuid; k uuid; rid uuid; rid2 uuid; rid3 uuid; cid uuid:=gen_random_uuid(); sid uuid; u uuid; x jsonb; q jsonb; tok text; ref text; o text; pay text; marca text; hoy date:=(now() at time zone 'America/Mexico_City')::date;
begin
 if exists(select 1 from public.hila_configuracion where saldos_habilitados) then raise exception 'Saldo no debe estar activo'; end if;
 if has_function_privilege('authenticated','public.hila_saldo_emision_aplicar_interno_prod(uuid)','EXECUTE') or has_function_privilege('service_role','public.hila_saldo_emision_aplicar_interno_prod(uuid)','EXECUTE') or has_function_privilege('anon','public.hila_saldo_emision_preparar_interno_prod(uuid,uuid[],integer[],text,date,uuid,integer,date,integer,text,text)','EXECUTE') then raise exception 'Permisos de emision expuestos'; end if;
 begin
  select usuario_id into u from public.hila_manager_usuarios where activo and reembolsos_autorizados order by usuario_id limit 1;
  if u is null then raise exception 'Falta operador de cancelacion para regresion'; end if;
  perform set_config('request.jwt.claim.sub',u::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
  select d::date into fecha from generate_series((hoy+365)::timestamp,(hoy+730)::timestamp,interval '1 day') d
   where not exists(select 1 from public.salidas s where s.experiencia_id='vf' and s.fecha_salida=d::date) order by d limit 1;
  if fecha is null then raise exception 'Sin fecha libre para regresion'; end if;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,capacidad,precio_centavos,estado_publicacion,venta_habilitada)
  values('vf',fecha,fecha,4,580000,'abierta',true) returning id into v;
  update public.hila_configuracion set ventas_habilitadas=true,saldos_habilitados=true,politica_cancelacion_prod='comision_real',reembolsos_habilitados=true where id;
  i:=gen_random_uuid();j:=gen_random_uuid();k:=gen_random_uuid();
  x:=public.hila_preparar_checkout_prod(i,array[v],1,'Regresion saldo','saldo@example.invalid',580000);
  if x->>'ok' is distinct from 'true' then raise exception 'No se preparo compra original'; end if;
  rid:=(x->>'reserva_id')::uuid;ref:=x->>'referencia_externa';o:='ORDREG'||upper(replace(i::text,'-',''));pay:='PAYREG'||upper(replace(i::text,'-',''));
  x:=public.hila_asociar_orden_prod(i,o,ref,580000);if x->>'ok' is distinct from 'true' then raise exception 'No se asocio compra original'; end if;
  x:=public.hila_confirmar_pago_prod(i,o,pay,ref,580000,580000,1,true);if x->>'ok' is distinct from 'true' then raise exception 'No se confirmo compra original'; end if;
  q:=public.hila_cancelacion_cotizar_interno_prod(rid,array[v],array[1],'cliente',hoy,null,null,'saldo');
  if q->>'ok' is distinct from 'true' or (q->>'total_estimado_centavos')::integer<>580000 then raise exception 'Cotizacion saldo incorrecta: %',q; end if;
  x:=public.hila_saldo_emision_preparar_interno_prod(rid,array[v],array[1],'cliente',hoy,cid,580000,hoy,null,null,'saldo');
  if x->>'estado' is distinct from 'preparado' then raise exception 'Preparacion saldo incorrecta'; end if;
  -- Simula reclamacion interna y verificacion previa sin llamar al proveedor.
  x:=public.hila_manager_cancelacion_caso_prod(cid,'iniciar');
  x:=public.hila_cancelacion_datos_prod(cid,true);if x->>'estado' is distinct from 'solicitado' then raise exception 'No se reclamo saldo'; end if;
  x:=public.hila_saldo_emision_aplicar_interno_prod(cid);sid:=(x->>'saldo_id')::uuid;tok:=x->>'codigo';
  if x->>'ok' is distinct from 'true' or tok is null or (x->>'importe_centavos')::integer<>580000 or public.hila_ocupacion(v)<>0
   or (select estado from public.pagos where reserva_id=rid)<>'aprobado' then raise exception 'Emision o liberacion incorrecta'; end if;
  x:=public.hila_saldo_emision_aplicar_interno_prod(cid);
  if x->>'ya_emitido' is distinct from 'true' or x ? 'codigo' or (select count(*) from public.hila_saldos_prod where cancelacion_id=cid)<>1 then raise exception 'Emision duplicada'; end if;
  x:=public.hila_preparar_checkout_prod(j,array[v],1,'Regresion saldo','saldo@example.invalid',580000);
  if x->>'ok' is distinct from 'true' then raise exception 'No se preparo canje'; end if;rid2:=(x->>'reserva_id')::uuid;
  x:=public.hila_saldo_retener_interno_prod(j,tok,400000);
  if x->>'ok' is distinct from 'true' or public.hila_saldo_importe_disponible_interno_prod(sid)<>180000 then raise exception 'Retencion incorrecta'; end if;
  x:=public.hila_saldo_retener_interno_prod(j,tok,400000);if x->>'reintento' is distinct from 'true' then raise exception 'Retencion no idempotente'; end if;
  ref:='hila-prod-'||j::text;o:='ORDREG'||upper(replace(j::text,'-',''));pay:='PAYREG'||upper(replace(j::text,'-',''));
  -- Solo fixture: la compra se confirma con el motor actual para ensayar el libro.
  -- La integración futura verificará exclusivamente la diferencia externa de 1800.
  x:=public.hila_asociar_orden_prod(j,o,ref,580000);
  x:=public.hila_confirmar_pago_prod(j,o,pay,ref,580000,580000,1,true);if x->>'ok' is distinct from 'true' then raise exception 'Fixture confirmacion'; end if;
  x:=public.hila_saldo_finalizar_interno_prod(j,'consumido');
  if x->>'estado' is distinct from 'consumido' or public.hila_saldo_importe_disponible_interno_prod(sid)<>180000 then raise exception 'Consumo incorrecto'; end if;
  x:=public.hila_preparar_checkout_prod(k,array[v],1,'Regresion otro','otro@example.invalid',580000);
  if x->>'ok' is distinct from 'true' then raise exception 'No se preparo segundo intento'; end if;rid3:=(x->>'reserva_id')::uuid;
  x:=public.hila_saldo_retener_interno_prod(k,tok,180000);if x->>'ok' is distinct from 'false' then raise exception 'Saldo aceptado para correo diferente'; end if;
  -- Fixture: se ajusta el titular antes de probar un nuevo intento, sin cliente real.
  update public.reservas set correo_comprador='saldo@example.invalid' where id=rid3;
  x:=public.hila_saldo_retener_interno_prod(k,tok,180001);if x->>'ok' is distinct from 'false' then raise exception 'Sobregiro aceptado'; end if;
  x:=public.hila_saldo_retener_interno_prod(k,tok,180000);if x->>'ok' is distinct from 'true' or public.hila_saldo_importe_disponible_interno_prod(sid)<>0 then raise exception 'Remanente incorrecto'; end if;
  -- Fixture de expiracion conciliada: no se libera saldo simplemente por reloj.
  ref:='hila-prod-'||k::text;o:='ORDREG'||upper(replace(k::text,'-',''));
  x:=public.hila_asociar_orden_prod(k,o,ref,580000);
  if x->>'ok' is distinct from 'true' then raise exception 'Fixture asociacion de orden para liberacion'; end if;
  x:=public.hila_liberar_checkout_prod(k,o,ref,580000,'expired');
  if x->>'ok' is distinct from 'true' then raise exception 'Fixture conciliacion de orden expirada'; end if;
  x:=public.hila_saldo_finalizar_interno_prod(k,'liberado');
  if x->>'estado' is distinct from 'liberado' or public.hila_saldo_importe_disponible_interno_prod(sid)<>180000 then raise exception 'Liberacion incorrecta'; end if;
  update public.hila_saldos_prod set emitido_en=now()-interval '7 months',expira_en=(((now()-interval '7 months') at time zone 'America/Mexico_City')+interval '6 months') at time zone 'America/Mexico_City' where id=sid;
  if public.hila_saldo_importe_disponible_interno_prod(sid)<>0 then raise exception 'Saldo vencido disponible'; end if;
  raise exception using errcode='PZ017',message='ROLLBACK_REGRESION_017';
 exception when sqlstate 'PZ017' then
  get stacked diagnostics marca=message_text;
  if marca<>'ROLLBACK_REGRESION_017' then raise; end if;
 end;
 if exists(select 1 from public.hila_configuracion where ventas_habilitadas or saldos_habilitados) or exists(select 1 from public.hila_saldos_prod where id=sid) or exists(select 1 from public.reservas where id in (rid,rid2,rid3)) or exists(select 1 from public.salidas where id=v) then raise exception 'No se revirtio la prueba'; end if;
end $regresion$;
commit;
select 'HILA PROD: emision privada y libro de saldo verificados (sin activar)' as resultado,
 (select saldos_habilitados from public.hila_configuracion where id) as saldos_habilitados,
 (select count(*) from public.hila_saldos_prod) as saldos_emitidos;
