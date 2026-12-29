-- HILA-dev: preflight de seguridad para impedir devoluciones con alcance no conciliable.
-- No cambia pagos, inventario, solicitudes existentes ni llama a Mercado Pago.
begin;
select public.hila_checkout_qa_bloquear();
do $$ begin
 if to_regprocedure('public.hila_aplicar_parcial_interno_qa(uuid,uuid)') is null then raise exception 'Instala primero 202612290025'; end if;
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
 if cardinality(ss) is null or cardinality(ss)<1 or cardinality(ss) is distinct from (select count(*)::integer from public.detalle_reserva where reserva_id=r.id)
 or cardinality(ss) is distinct from (select count(*)::integer from public.detalle_reserva d where d.reserva_id=r.id and d.salida_id=any(ss))
 or cardinality(nn) is null or cardinality(nn)<1 or cardinality(nn) is distinct from (select count(*)::integer from public.participantes p where p.reserva_id=r.id and p.numero=any(nn))
 or (modo='total' and cardinality(nn) is distinct from r.cantidad)
 or (modo='parcial' and cardinality(nn)>=r.cantidad)
 then return fallo||jsonb_build_object('error','Esta resolución aún requiere revisión manual: solo se ejecutan devoluciones completas de toda la reserva o parciales de algunos participantes en todas sus experiencias. No se enviará ninguna devolución.'); end if;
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



revoke all on function public.hila_manager_reembolso_preparar_qa(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_reembolso_preparar_qa(uuid,text) to authenticated;
commit;
select 'Prevalidación integral de reembolsos QA instalada.' as resultado, (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
