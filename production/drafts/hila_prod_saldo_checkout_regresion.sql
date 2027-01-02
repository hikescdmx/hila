-- BORRADOR: NO EJECUTAR EN PRODUCCION. Correr tras borrador checkout
-- en ambiente aislado. Todas las mutaciones de fixtures se revierten.
begin;
do $regresion$
declare fecha date; v uuid; w uuid; i uuid; j uuid; k uuid; l uuid; m uuid; rid uuid; rid2 uuid; rid3 uuid; cid uuid:=gen_random_uuid(); sid uuid; u uuid; x jsonb; q jsonb; tok text; ref text; o text; pay text; marca text; hoy date:=(now() at time zone 'America/Mexico_City')::date;
begin
 if exists(select 1 from public.hila_configuracion where saldos_habilitados) then raise exception 'Saldo no debe estar activo'; end if;
 if has_function_privilege('authenticated','public.hila_saldo_emision_aplicar_interno_prod(uuid)','EXECUTE') or has_function_privilege('service_role','public.hila_saldo_emision_aplicar_interno_prod(uuid)','EXECUTE') or has_function_privilege('anon','public.hila_saldo_emision_preparar_interno_prod(uuid,uuid[],integer[],text,date,uuid,integer,date,integer,text,text)','EXECUTE') then raise exception 'Permisos de emision expuestos'; end if;
 begin
  select usuario_id into u from public.hila_manager_usuarios where activo and reembolsos_autorizados order by usuario_id limit 1;
  if u is null then raise exception 'Falta operador de cancelacion para regresion'; end if;
  perform set_config('request.jwt.claim.sub',u::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
  select d::date into fecha from generate_series((hoy+365)::timestamp,(hoy+730)::timestamp,interval '1 day') d
   where not exists(select 1 from public.salidas s where s.experiencia_id='vf' and s.fecha_salida in (d::date,d::date+1)) order by d limit 1;
  if fecha is null then raise exception 'Sin fecha libre para regresion'; end if;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,capacidad,precio_centavos,estado_publicacion,venta_habilitada)
  values('vf',fecha,fecha,4,580000,'abierta',true) returning id into v;
  update public.hila_configuracion set ventas_habilitadas=true,saldos_habilitados=true,registro_habilitado=true,registro_version='REGRESION-SALDO',politica_cancelacion_prod='comision_real',reembolsos_habilitados=true where id;
  i:=gen_random_uuid();j:=gen_random_uuid();k:=gen_random_uuid();l:=gen_random_uuid();m:=gen_random_uuid();
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,capacidad,precio_centavos,estado_publicacion,venta_habilitada) values('vf',fecha+1,fecha+1,4,400000,'abierta',true) returning id into w;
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

  -- Compra original 5800. Primer canje 4000 cubierto integramente con saldo.
  q:=public.hila_saldo_cotizar_interno_prod(array[w],1,'otro@example.invalid',tok);
  if q->>'ok' is distinct from 'false' then raise exception 'Cotizacion revela saldo a otro titular'; end if;
  q:=public.hila_saldo_cotizar_interno_prod(array[w],1,'SALDO@example.invalid',tok);
  if q->>'saldo_aplicado_centavos' is distinct from '400000' or q->>'importe_mp_centavos' is distinct from '0' or q->>'saldo_restante_centavos' is distinct from '180000' then raise exception 'Cotizacion total incorrecta'; end if;
  x:=public.hila_saldo_preparar_checkout_interno_prod(j,array[w],1,'Regresion saldo','saldo@example.invalid',400000,tok,399999);
  if x->>'ok' is distinct from 'false' or exists(select 1 from public.hila_checkout_intentos where id=j) then raise exception 'Cotizacion obsoleta dejo apartado'; end if;
  x:=public.hila_saldo_preparar_checkout_interno_prod(j,array[w],1,'Regresion saldo','saldo@example.invalid',400000,tok,400000);
  if x->>'ok' is distinct from 'true' then raise exception 'Preparacion total fallo'; end if;
  rid2:=(x->>'reserva_id')::uuid;
  if public.hila_reserva_liquidada_interno_prod(rid2) then raise exception 'Retencion considerada pago'; end if;
  x:=public.hila_asociar_orden_prod(j,'ORDREG'||upper(replace(j::text,'-','')),x->>'referencia_externa',400000);
  if x->>'ok' is distinct from 'false' then raise exception 'Ruta MP heredada acepta saldo'; end if;
  x:=public.hila_saldo_confirmar_total_interno_prod(j);
  if x->>'ok' is distinct from 'true' or not public.hila_reserva_liquidada_interno_prod(rid2)
   or not public.hila_registro_reserva_elegible(rid2) or not public.hila_correo_reserva_elegible_prod(rid2)
   or exists(select 1 from public.pagos where reserva_id=rid2)
   or (select count(*) from public.hila_correos_prod where reserva_id=rid2 and tipo='compra_confirmada')<>1
   or public.hila_saldo_importe_disponible_interno_prod(sid)<>180000 then raise exception 'Liquidacion total incorrecta'; end if;
  x:=public.hila_saldo_confirmar_total_interno_prod(j);
  if x->>'reintento' is distinct from 'true' or public.hila_saldo_importe_disponible_interno_prod(sid)<>180000 then raise exception 'Doble consumo'; end if;

  -- Segunda compra 5800: remanente 1800, diferencia 4000.
  q:=public.hila_saldo_cotizar_interno_prod(array[v],1,'saldo@example.invalid',tok);
  if q->>'saldo_aplicado_centavos' is distinct from '180000' or q->>'importe_mp_centavos' is distinct from '400000' then raise exception 'Cotizacion mixta incorrecta'; end if;
  x:=public.hila_saldo_preparar_checkout_interno_prod(k,array[v],1,'Regresion saldo','saldo@example.invalid',580000,tok,180000);
  if x->>'ok' is distinct from 'true' then raise exception 'Preparacion mixta fallo'; end if;
  rid3:=(x->>'reserva_id')::uuid;ref:=x->>'referencia_externa';o:='ORDREG'||upper(replace(k::text,'-',''));
  x:=public.hila_saldo_asociar_orden_interno_prod(k,o,ref,580000);
  if x->>'ok' is distinct from 'false' then raise exception 'Asociacion por importe completo aceptada'; end if;
  x:=public.hila_saldo_asociar_orden_interno_prod(k,o,ref,400000);
  if x->>'ok' is distinct from 'true' then raise exception 'Asociacion mixta fallo'; end if;
  x:=public.hila_liberar_checkout_prod(k,o,ref,580000,'expired');
  if x->>'ok' is distinct from 'false' then raise exception 'Ruta heredada libero saldo'; end if;
  x:=public.hila_saldo_liberar_checkout_interno_prod(k,o,ref,400000,'expired');
  if x->>'ok' is distinct from 'true' or public.hila_saldo_importe_disponible_interno_prod(sid)<>180000 then raise exception 'Liberacion mixta incorrecta'; end if;

  -- Reintento con nueva orden; saldo se consume una sola vez tras ingreso de 4000.
  x:=public.hila_saldo_preparar_checkout_interno_prod(l,array[v],1,'Regresion saldo','saldo@example.invalid',580000,tok,180000);
  if x->>'ok' is distinct from 'true' then raise exception 'Preparacion posterior a expiracion fallo'; end if;
  ref:=x->>'referencia_externa';o:='ORDREG'||upper(replace(l::text,'-',''));pay:='PAYREG'||upper(replace(l::text,'-',''));
  if public.hila_saldo_asociar_orden_interno_prod(l,o,ref,400000)->>'ok' is distinct from 'true' then raise exception 'Asociacion fallo'; end if;
  x:=public.hila_confirmar_pago_prod(l,o,pay,ref,580000,600000,24,true);
  if x->>'ok' is distinct from 'false' then raise exception 'Ruta heredada confirma saldo'; end if;
  x:=public.hila_saldo_confirmar_pago_interno_prod(l,o,pay,ref,400000,430000,24,true);
  if x->>'ok' is distinct from 'true' then raise exception 'Confirmacion mixta fallo'; end if;
  m:=(x->>'reserva_id')::uuid;
  if not public.hila_reserva_liquidada_interno_prod(m) or not public.hila_registro_reserva_elegible(m)
   or (select count(*) from public.pagos where reserva_id=m and monto_centavos=400000 and pagado_cliente_centavos=430000 and mensualidades=24)<>1
   or (select count(*) from public.hila_correos_prod where reserva_id=m and tipo='compra_confirmada')<>1
   or public.hila_saldo_importe_disponible_interno_prod(sid)<>0 then raise exception 'Liquidacion mixta incorrecta'; end if;
  x:=public.hila_saldo_confirmar_pago_interno_prod(l,o,pay,ref,400000,430000,24,true);
  if x->>'reintento' is distinct from 'true' then raise exception 'Confirmacion duplicada'; end if;
  raise exception using errcode='PZ019',message='ROLLBACK_REGRESION_SALDO_CHECKOUT';
 exception when sqlstate 'PZ019' then
  get stacked diagnostics marca=message_text;
  if marca<>'ROLLBACK_REGRESION_SALDO_CHECKOUT' then raise; end if;
 end;
 if exists(select 1 from public.hila_configuracion where ventas_habilitadas or saldos_habilitados)
 or exists(select 1 from public.hila_saldos_prod where id=sid)
 or exists(select 1 from public.reservas where id in (rid,rid2,rid3,m))
 or exists(select 1 from public.salidas where id in(v,w)) then raise exception 'Prueba no revertida'; end if;
end $regresion$;
rollback;
