-- HILA QA: separa precio de reserva, pago del comprador y reembolso informado por MP.
-- Solo reembolso total, sin cambios en cupos ni pagos reales.
begin;
select public.hila_checkout_qa_bloquear();
alter table public.hila_reembolsos_qa
 add column if not exists pagado_mp_centavos integer,
 add column if not exists mensualidades_mp integer,
 add column if not exists transaccion_mp_id text,
 add column if not exists reembolso_mp_centavos integer;

-- El backend registra una instantánea del pago YA verificado contra la orden;
-- la cantidad de HILA no se modifica. El comprador puede tener costos de financiación.
create or replace function public.hila_reembolso_datos_pago_qa(p_id uuid,p_orden_id text,p_importe_centavos integer,p_pagado_mp_centavos integer,p_mensualidades integer,p_transaccion text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare f public.hila_reembolsos_qa; fallo jsonb:=jsonb_build_object('ok',false,'ambiente','prueba');
begin
 perform public.hila_checkout_qa_bloquear();
 select * into f from public.hila_reembolsos_qa where solicitud_id=p_id for update;
 if f.solicitud_id is null or f.estado<>'solicitado' or f.orden_id is distinct from p_orden_id
 or f.importe_centavos is distinct from p_importe_centavos or p_pagado_mp_centavos is null
 or p_pagado_mp_centavos<p_importe_centavos or (p_pagado_mp_centavos>p_importe_centavos and coalesce(p_mensualidades,0) not between 2 and 12)
 or (p_mensualidades is not null and p_mensualidades not between 1 and 12)
 or p_transaccion is null or p_transaccion !~ '^PAY[A-Z0-9]{1,80}$'
 then return fallo||jsonb_build_object('error','Datos del pago no válidos.'); end if;
 if f.pagado_mp_centavos is not null then
  if f.pagado_mp_centavos is distinct from p_pagado_mp_centavos or f.mensualidades_mp is distinct from p_mensualidades or f.transaccion_mp_id is distinct from p_transaccion
  then return fallo||jsonb_build_object('error','La instantánea del pago cambió.'); end if;
 else
  update public.hila_reembolsos_qa set pagado_mp_centavos=p_pagado_mp_centavos,mensualidades_mp=p_mensualidades,transaccion_mp_id=p_transaccion where solicitud_id=p_id;
 end if;
 return jsonb_build_object('ok',true,'ambiente','prueba');
end $$;

create or replace function public.hila_manager_reembolso_preparar_qa(p_id uuid,p_accion text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid; c public.hila_cancelaciones_qa; f public.hila_reembolsos_qa; r public.reservas; q jsonb; orden text;
 ss uuid[]; nn integer[]; fallo jsonb:=jsonb_build_object('ok',false,'ambiente','prueba');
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
   'importe_centavos',f.importe_centavos,'estado',f.estado,'enviar',false,'pagado_mp_centavos',f.pagado_mp_centavos,'mensualidades_mp',f.mensualidades_mp,'transaccion_mp_id',f.transaccion_mp_id,'reembolso_mp_centavos',f.reembolso_mp_centavos);
 end if;
 r:=public.hila_cancelacion_reserva_qa(c.reserva_id);
 if r.id is null or c.estado<>'pendiente_revision' or c.estimacion->>'politica' is distinct from 'HILA-QA-v3'
 or c.solicitud->>'solucion' is distinct from 'reembolso'
 or (c.estimacion->>'total_estimado_centavos')::integer is distinct from r.total_centavos
 then return fallo||jsonb_build_object('error','Solo se admite una solicitud vigente QA v3 por el total de la reserva.'); end if;
 select array_agg(v::uuid order by v::uuid) into ss from jsonb_array_elements_text(c.solicitud->'salidas') v;
 select array_agg(v::integer order by v::integer) into nn from jsonb_array_elements_text(c.solicitud->'numeros') v;
 if cardinality(ss) is distinct from (select count(*)::integer from public.detalle_reserva where reserva_id=r.id)
 or cardinality(nn) is distinct from r.cantidad then return fallo||jsonb_build_object('error','Esta primera prueba requiere todas las salidas y todos los participantes.'); end if;
 q:=public.hila_cancelacion_calcular_auto_qa(r.id,ss,nn,c.solicitud->>'motivo','reembolso',(c.solicitud->>'fecha_aviso')::date);
 if q->>'ok' is distinct from 'true' or (q->>'total_estimado_centavos')::integer is distinct from r.total_centavos
 then return fallo||jsonb_build_object('error','La estimación ya no coincide con la compra.'); end if;
 select i.orden_id into orden from public.intentos_checkout_qa i where i.id=r.id and i.confirmado_en is not null;
 if orden is null or orden !~ '^ORDTST[A-Z0-9]{1,64}$' then return fallo||jsonb_build_object('error','Orden de prueba no vinculada.'); end if;
 if p_accion='iniciar' then
  insert into public.hila_reembolsos_qa(solicitud_id,reserva_id,orden_id,importe_centavos,operador) values(p_id,r.id,orden,r.total_centavos,u);
 end if;
 return jsonb_build_object('ok',true,'ambiente','prueba','solicitud_id',p_id,'reserva_id',r.id,'orden_id',orden,'importe_centavos',r.total_centavos,
  'estado',case when p_accion='iniciar' then 'solicitado' else 'elegible' end,'enviar',p_accion='iniciar');
end $$;


-- Verificación por GET de Mercado Pago: el importe del proveedor se conserva aparte.
-- En operación financiada solo se admite confirmación total y un monto igual a
-- la base o al total pagado original; discrepancias permanecen bajo revisión.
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
  return jsonb_build_object('ok',true,'ambiente','prueba','estado','confirmado','reembolso_mp_centavos',f.reembolso_mp_centavos);
 end if;
 update public.hila_reembolsos_qa set estado=p_estado,referencia_reembolso=p_referencia,reembolso_mp_centavos=p_reembolso_mp_centavos,confirmado_en=case when p_estado='confirmado' then now() else null end where solicitud_id=p_id;
 return jsonb_build_object('ok',true,'ambiente','prueba','estado',p_estado,'reembolso_mp_centavos',p_reembolso_mp_centavos);
end $$;
revoke all on function public.hila_reembolso_datos_pago_qa(uuid,text,integer,integer,integer,text),public.hila_reembolso_resultado_fin_qa(uuid,text,integer,text,text,integer),public.hila_reembolso_resultado_qa(uuid,text,integer,text,text) from public,anon,authenticated,service_role;
grant execute on function public.hila_reembolso_datos_pago_qa(uuid,text,integer,integer,integer,text),public.hila_reembolso_resultado_fin_qa(uuid,text,integer,text,text,integer) to service_role;

create or replace function public.hila_manager_cancelacion_contexto_qa(p_reserva_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r public.reservas; salidas jsonb; personas jsonb; casos jsonb;
begin
 perform public.hila_manager_autorizar_qa();
 r:=public.hila_cancelacion_reserva_qa(p_reserva_id);
 if r.id is null then return jsonb_build_object('ok',false,'ambiente','prueba','error','Reserva QA no elegible.'); end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'nombre',e.nombre,'fecha',s.fecha_salida,'precio_centavos',d.precio_unitario_centavos) order by s.fecha_salida,s.id),'[]') into salidas
 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id where d.reserva_id=r.id;
 select coalesce(jsonb_agg(jsonb_build_object('numero',p.numero,'estado',p.estado) order by p.numero),'[]') into personas
 from public.participantes p where p.reserva_id=r.id;
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'estado',c.estado,'creado_en',c.creado_en,'solicitud',c.solicitud,'estimacion',c.estimacion,'reembolso',(select jsonb_build_object('estado',f.estado,'importe_centavos',f.importe_centavos,'creado_en',f.creado_en,'confirmado_en',f.confirmado_en,'pagado_mp_centavos',f.pagado_mp_centavos,'mensualidades_mp',f.mensualidades_mp,'reembolso_mp_centavos',f.reembolso_mp_centavos) from public.hila_reembolsos_qa f where f.solicitud_id=c.id)) order by c.creado_en desc),'[]') into casos
 from (select * from public.hila_cancelaciones_qa where reserva_id=r.id order by creado_en desc limit 20) c;
 return jsonb_build_object('ok',true,'ambiente','prueba','total_centavos',r.total_centavos,'fecha_pago',(r.pagada_en at time zone 'America/Mexico_City')::date,'hoy',(now() at time zone 'America/Mexico_City')::date,'salidas',salidas,'participantes',personas,'casos',casos);
end $$;



do $$ begin
 if has_function_privilege('authenticated','public.hila_reembolso_datos_pago_qa(uuid,text,integer,integer,integer,text)','EXECUTE')
 or has_function_privilege('authenticated','public.hila_reembolso_resultado_fin_qa(uuid,text,integer,text,text,integer)','EXECUTE')
 or has_function_privilege('anon','public.hila_manager_reembolso_preparar_qa(uuid,text)','EXECUTE')
 or has_function_privilege('service_role','public.hila_reembolso_resultado_qa(uuid,text,integer,text,text)','EXECUTE')
 then raise exception 'Permisos inesperados'; end if;
 perform public.hila_checkout_qa_bloquear();
end $$;
commit;
select 'Reembolsos completos QA: financiación separada del precio HILA.' as resultado,
 (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
