-- HILA QA: reembolsos sucesivos, únicamente sin penalización y con historial conciliado.
-- NO habilita ventas reales; instala controles, no llama a Mercado Pago.
begin;
select public.hila_checkout_qa_bloquear();
create or replace function public.hila_sucesivo_paso_qa(p_activos jsonb,p_salidas uuid[],p_numeros integer[],p_motivo text,p_fecha date)
returns jsonb language plpgsql immutable set search_path='' as $$
declare fallo jsonb:=jsonb_build_object('ok',false,'ambiente','prueba');
 afectados jsonb; restantes jsonb; cantidad integer; ajuste bigint; base bigint; saldo bigint;
begin
 if p_fecha is null or p_motivo is null or p_motivo not in ('cliente','hila','clima','cambio_hila')
 or coalesce(cardinality(p_salidas),0) not between 1 and 4
 or coalesce(cardinality(p_numeros),0) not between 1 and 6
 or jsonb_typeof(p_activos) is distinct from 'array'
 or exists(select 1 from unnest(p_salidas) v where v is null) or exists(select 1 from unnest(p_numeros) v where v is null)
 or cardinality(p_salidas)<>(select count(distinct v) from unnest(p_salidas) v)
 or cardinality(p_numeros)<>(select count(distinct v) from unnest(p_numeros) v)
 then return fallo||jsonb_build_object('error','Selección inválida.'); end if;
 with a as (select * from jsonb_to_recordset(p_activos) x(salida_id uuid,participante integer,nombre text,fecha date,bruto bigint,pagado_centavos bigint)),
 m as(select *,salida_id=any(p_salidas) and participante=any(p_numeros) as afecta from a),
 resto as(select *,count(*) over(partition by participante) as quedan,
 sum(bruto) over(partition by participante order by salida_id rows unbounded preceding) as acum from m where not afecta),
 recalculo as(select *,case quedan when 2 then 5 when 3 then 8 when 4 then 10 else 0 end as tasa from resto),
 nuevos as(select *,case when p_motivo='cliente' and participante=any(p_numeros)
 then (bruto-round(acum*tasa/100)+round((acum-bruto)*tasa/100))::bigint else pagado_centavos end as nuevo from recalculo),
 diferencias as(select participante,sum(nuevo-pagado_centavos) as delta from nuevos group by participante),
 final as(select n.*,case when d.delta>0 then n.nuevo else n.pagado_centavos end as neto from nuevos n join diferencias d using(participante))
 select (select jsonb_agg(jsonb_build_object('salida_id',salida_id,'participante',participante,'nombre',nombre,'fecha',fecha,'dias',fecha-p_fecha,'pagado_centavos',pagado_centavos,'porcentaje',100,'base_centavos',pagado_centavos) order by fecha,salida_id,participante) from m where afecta),
 (select coalesce(jsonb_agg(jsonb_build_object('salida_id',salida_id,'participante',participante,'nombre',nombre,'fecha',fecha,'bruto',bruto,'pagado_centavos',neto) order by salida_id,participante),'[]'::jsonb) from final),
 (select count(*)::integer from m where afecta),
 (select coalesce(sum(greatest(0,delta)),0)::bigint from diferencias),
 (select coalesce(sum(pagado_centavos),0)::bigint from m where afecta),
 (select coalesce(sum(neto),0)::bigint from final)
 into afectados,restantes,cantidad,ajuste,base,saldo;
 if cantidad<>cardinality(p_salidas)*cardinality(p_numeros) then return fallo||jsonb_build_object('error','La selección incluye un lugar ya cancelado o inexistente.'); end if;
 if p_motivo='cliente' and exists(select 1 from jsonb_array_elements(afectados) l where (l->>'dias')::integer<15)
 then return fallo||jsonb_build_object('error','El reembolso sucesivo de 50% o 0% requiere revisión manual.'); end if;
 if p_motivo<>'cliente' and exists(select 1 from jsonb_array_elements(p_activos) l where (l->>'salida_id')::uuid=any(p_salidas) and not((l->>'participante')::integer=any(p_numeros)))
 then return fallo||jsonb_build_object('error','Para cancelación HILA deben incluirse todos los lugares activos de las salidas elegidas.'); end if;
 if base-ajuste<=0 then return fallo||jsonb_build_object('error','El importe no es positivo; requiere revisión manual.'); end if;
 if saldo+base-ajuste is distinct from (select sum((l->>'pagado_centavos')::bigint) from jsonb_array_elements(p_activos) l)
 then return fallo||jsonb_build_object('error','El saldo no concilia.'); end if;
 return jsonb_build_object('ok',true,'ambiente','prueba','lineas',afectados,'restantes',restantes,'lugares_afectados',cantidad,'importe_afectado_centavos',base,'base_centavos',base,'ajuste_descuento_centavos',ajuste,'total_estimado_centavos',base-ajuste,'saldo_posterior_centavos',saldo);
end $$;
revoke all on function public.hila_sucesivo_paso_qa(jsonb,uuid[],integer[],text,date) from public,anon,authenticated,service_role;

create or replace function public.hila_sucesivo_base_qa(p_reserva uuid)
returns jsonb language plpgsql stable set search_path='' as $$
declare r public.reservas; h record; activos jsonb; q jsonb; ss uuid[]; nn integer[]; previo bigint:=0;
 historial jsonb:='[]'::jsonb; fallo jsonb:=jsonb_build_object('ok',false,'ambiente','prueba');
begin
 r:=public.hila_cancelacion_reserva_qa(p_reserva);
 if r.id is null then return fallo||jsonb_build_object('error','Reserva QA no elegible.'); end if;
 with a as(select d.salida_id,s.fecha_salida as fecha,e.nombre,p.numero as participante,d.precio_unitario_centavos::bigint as bruto
 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id
 cross join public.participantes p where d.reserva_id=r.id and p.reserva_id=r.id),
 b as(select *,sum(bruto) over(order by salida_id,participante rows unbounded preceding) as acum from a)
 select coalesce(jsonb_agg(jsonb_build_object('salida_id',salida_id,'participante',participante,'nombre',nombre,'fecha',fecha,'bruto',bruto,'pagado_centavos',bruto-round(acum*r.descuento_pct/100)+round((acum-bruto)*r.descuento_pct/100)) order by salida_id,participante),'[]'::jsonb) into activos from b;
 if jsonb_array_length(activos)<>(select count(*) from public.detalle_reserva where reserva_id=r.id)*r.cantidad
 or (select sum((l->>'bruto')::bigint) from jsonb_array_elements(activos) l) is distinct from r.subtotal_centavos::bigint
 or (select sum((l->>'pagado_centavos')::bigint) from jsonb_array_elements(activos) l) is distinct from r.total_centavos::bigint
 then return fallo||jsonb_build_object('error','Compra original no conciliada.'); end if;
 for h in select f.*,c.solicitud,c.estimacion,c.reserva_id as reserva_solicitud from public.hila_reembolsos_qa f join public.hila_cancelaciones_qa c on c.id=f.solicitud_id
 where f.reserva_id=r.id and f.aplicado_en is not null order by f.aplicado_en,f.solicitud_id
 loop
  if h.tipo<>'parcial' or h.estado<>'confirmado' or h.confirmado_en is null or h.referencia_reembolso is null
  or h.transaccion_mp_id is null or h.pagado_mp_centavos is null
  or h.reserva_solicitud is distinct from r.id or h.precio_reserva_centavos is distinct from r.total_centavos
  or h.reembolso_mp_centavos is distinct from h.importe_centavos or h.estimacion->>'politica' is distinct from 'HILA-QA-v3'
  or h.solicitud->>'solucion' is distinct from 'reembolso'
  or exists(select 1 from jsonb_array_elements(h.estimacion->'lineas') l where (l->>'porcentaje')::integer is distinct from 100)
  or not exists(select 1 from public.intentos_checkout_qa i where i.id=r.id and i.orden_id=h.orden_id and i.confirmado_en is not null)
  then return fallo||jsonb_build_object('error','Historial requiere revisión manual.'); end if;
  select array_agg(l::uuid order by l::uuid) into ss from jsonb_array_elements_text(h.solicitud->'salidas') l;
  select array_agg(l::integer order by l::integer) into nn from jsonb_array_elements_text(h.solicitud->'numeros') l;
  q:=public.hila_sucesivo_paso_qa(activos,ss,nn,h.solicitud->>'motivo',(h.solicitud->>'fecha_aviso')::date);
  if q->>'ok' is distinct from 'true' or (q->>'total_estimado_centavos')::integer is distinct from h.importe_centavos
  or (h.estimacion->>'total_estimado_centavos')::integer is distinct from h.importe_centavos
  or (q->>'lugares_afectados')::integer is distinct from h.lugares_liberados
  or h.lugares_liberados is distinct from (select count(*)::integer from public.hila_cupos_cancelados_qa k where k.solicitud_id=h.solicitud_id)
  or exists(select 1 from public.hila_cupos_cancelados_qa k where k.solicitud_id=h.solicitud_id and (k.reserva_id<>r.id or not(k.salida_id=any(ss)) or not(k.numero=any(nn))))
  then return fallo||jsonb_build_object('error','Historial no coincide con el cálculo o los cupos.'); end if;
  activos:=q->'restantes'; previo:=previo+h.importe_centavos;
  historial:=historial||jsonb_build_array(jsonb_build_object('referencia',h.referencia_reembolso,'transaccion',h.transaccion_mp_id,'importe',h.importe_centavos,'pagado',h.pagado_mp_centavos,'meses',h.mensualidades_mp));
 end loop;
 if jsonb_array_length(activos)+(select count(*) from public.hila_cupos_cancelados_qa k where k.reserva_id=r.id)<>(select count(*) from public.detalle_reserva where reserva_id=r.id)*r.cantidad
 or exists(select 1 from jsonb_array_elements(activos) l join public.hila_cupos_cancelados_qa k on k.reserva_id=r.id and k.salida_id=(l->>'salida_id')::uuid and k.numero=(l->>'participante')::integer)
 or exists(select 1 from public.participantes p where p.reserva_id=r.id and p.cancelado_qa is distinct from (not exists(select 1 from jsonb_array_elements(activos) a where (a->>'participante')::integer=p.numero)))
 or coalesce((select sum((l->>'pagado_centavos')::bigint) from jsonb_array_elements(activos) l),0)+previo is distinct from r.total_centavos::bigint
 then return fallo||jsonb_build_object('error','Saldo o lugares activos no conciliados.'); end if;
 return jsonb_build_object('ok',true,'ambiente','prueba','activos',activos,'previos',historial,'devuelto_centavos',previo,'saldo_centavos',r.total_centavos-previo);
end $$;
revoke all on function public.hila_sucesivo_base_qa(uuid) from public,anon,authenticated,service_role;

-- Conservar garantías de unicidad de intención activa y referencia del proveedor.
alter table public.hila_reembolsos_qa drop constraint hila_reembolsos_qa_reserva_id_key, drop constraint hila_reembolsos_qa_orden_id_key;
create unique index hila_reembolso_una_intencion_activa_qa on public.hila_reembolsos_qa(reserva_id) where aplicado_en is null;
create unique index hila_reembolso_orden_activa_qa on public.hila_reembolsos_qa(orden_id) where aplicado_en is null;
alter table public.hila_cancelaciones_qa drop constraint hila_cancelaciones_qa_estado_check;
alter table public.hila_cancelaciones_qa add constraint hila_cancelaciones_qa_estado_check check(estado in ('pendiente_revision','descartada','resuelta'));
update public.hila_cancelaciones_qa c set estado='resuelta' where c.estado='pendiente_revision' and exists(select 1 from public.hila_reembolsos_qa f where f.solicitud_id=c.id and f.tipo='parcial' and f.estado='confirmado' and f.aplicado_en is not null);

create or replace function public.hila_reembolso_preparar_primero_qa(p_id uuid,p_accion text)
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
revoke all on function public.hila_reembolso_preparar_primero_qa(uuid,text) from public,anon,authenticated,service_role;
create or replace function public.hila_aplicar_parcial_primero_qa(p_id uuid,p_operador uuid)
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
revoke all on function public.hila_aplicar_parcial_primero_qa(uuid,uuid) from public,anon,authenticated,service_role;
create or replace function public.hila_cancelacion_calcular_auto_qa(p_reserva_id uuid,p_salidas uuid[],p_numeros integer[],p_motivo text,p_solucion text,p_fecha_aviso date)
returns jsonb language plpgsql set search_path='' as $$
declare q jsonb; importe integer; h jsonb; r public.reservas; hoy date:=(now() at time zone 'America/Mexico_City')::date;
begin
 if exists(select 1 from public.hila_reembolsos_qa f where f.reserva_id=p_reserva_id and f.aplicado_en is not null) then
  r:=public.hila_cancelacion_reserva_qa(p_reserva_id);
  if r.id is null or p_solucion is distinct from 'reembolso' or p_fecha_aviso is null or p_fecha_aviso>hoy or p_fecha_aviso<(r.pagada_en at time zone 'America/Mexico_City')::date
  then return jsonb_build_object('ok',false,'ambiente','prueba','error','Fecha o solución no elegible para reembolso sucesivo.'); end if;
  h:=public.hila_sucesivo_base_qa(p_reserva_id);
  if h->>'ok' is distinct from 'true' then return h; end if;
  q:=public.hila_sucesivo_paso_qa(h->'activos',p_salidas,p_numeros,p_motivo,p_fecha_aviso);
  if q->>'ok' is distinct from 'true' then return q; end if;
  importe:=(q->>'total_estimado_centavos')::integer;
  return (q-'restantes')||jsonb_build_object('politica','HILA-QA-v3','fecha_calculo',hoy,'fecha_aviso',p_fecha_aviso,'solucion','reembolso','importe_antes_comision_centavos',importe,'comision_estado','no_aplica','comision_centavos',0,'comision_fuente','politica_comercial_qa','comision_mp_verificada',false,'sucesivo',true,'saldo_anterior_centavos',(h->>'saldo_centavos')::bigint,'devuelto_previo_centavos',(h->>'devuelto_centavos')::bigint,'previos',h->'previos');
 end if;
 q:=public.hila_cancelacion_calcular_qa(p_reserva_id,p_salidas,p_numeros,p_motivo,p_solucion,0,p_fecha_aviso);
 if q->>'ok' is distinct from 'true' then return q; end if;
 importe:=(q->>'total_estimado_centavos')::integer;
 -- Cero es la deducción de la política comercial simulada, NO una comisión confirmada de Mercado Pago.
 return q||jsonb_build_object('politica','HILA-QA-v3','importe_antes_comision_centavos',importe,
  'comision_estado','no_aplica','comision_centavos',0,'comision_fuente','politica_comercial_qa',
  'comision_mp_verificada',false);
end $$;
revoke all on function public.hila_cancelacion_calcular_auto_qa(uuid,uuid[],integer[],text,text,date) from public,anon,authenticated,service_role;

create or replace function public.hila_manager_reembolso_preparar_qa(p_id uuid,p_accion text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid; c public.hila_cancelaciones_qa; f public.hila_reembolsos_qa; r public.reservas; h jsonb; q jsonb; ss uuid[]; nn integer[]; orden text; monto integer; fail jsonb:=jsonb_build_object('ok',false,'ambiente','prueba');
begin
 u:=public.hila_manager_autorizar_qa();
 if p_accion is null or p_accion not in ('consultar','iniciar') then return fail||jsonb_build_object('error','Acción inválida.'); end if;
 select * into c from public.hila_cancelaciones_qa where id=p_id;
 if c.id is null then return fail||jsonb_build_object('error','Solicitud no encontrada.'); end if;
 perform pg_advisory_xact_lock(hashtextextended(c.reserva_id::text,180018));
 select * into c from public.hila_cancelaciones_qa where id=p_id;
 select * into f from public.hila_reembolsos_qa where solicitud_id=p_id;
 if f.solicitud_id is not null and f.estado='confirmado' then
  return jsonb_build_object('ok',true,'ambiente','prueba','solicitud_id',p_id,'reserva_id',f.reserva_id,'orden_id',f.orden_id,'importe_centavos',f.importe_centavos,'precio_reserva_centavos',f.precio_reserva_centavos,'tipo',f.tipo,'estado',f.estado,'enviar',false,'pagado_mp_centavos',f.pagado_mp_centavos,'mensualidades_mp',f.mensualidades_mp,'transaccion_mp_id',f.transaccion_mp_id,'reembolso_mp_centavos',f.reembolso_mp_centavos);
 end if;
 if not exists(select 1 from public.hila_reembolsos_qa x where x.reserva_id=c.reserva_id and x.aplicado_en is not null) then return public.hila_reembolso_preparar_primero_qa(p_id,p_accion); end if;
 r:=public.hila_cancelacion_reserva_qa(c.reserva_id);
 if r.id is null or c.estado<>'pendiente_revision' or c.estimacion->>'politica' is distinct from 'HILA-QA-v3' or c.estimacion->>'sucesivo' is distinct from 'true'
 or c.solicitud->>'solucion' is distinct from 'reembolso' then return fail||jsonb_build_object('error','Solicitud sucesiva no elegible.'); end if;
 if exists(select 1 from public.hila_reembolsos_qa x where x.reserva_id=r.id and x.aplicado_en is null and x.solicitud_id<>p_id) then return fail||jsonb_build_object('error','Existe una devolución pendiente de conciliar.'); end if;
 h:=public.hila_sucesivo_base_qa(r.id);
 if h->>'ok' is distinct from 'true' then return h; end if;
 select i.orden_id into orden from public.intentos_checkout_qa i where i.id=r.id and i.confirmado_en is not null;
 if orden is null or orden !~ '^ORDTST[A-Z0-9]{1,64}$' or (select count(*) from public.pagos p where p.reserva_id=r.id)<>1 then return fail||jsonb_build_object('error','Orden o pago QA no conciliado.'); end if;
 select array_agg(v::uuid order by v::uuid) into ss from jsonb_array_elements_text(c.solicitud->'salidas') v;
 select array_agg(v::integer order by v::integer) into nn from jsonb_array_elements_text(c.solicitud->'numeros') v;
 q:=public.hila_cancelacion_calcular_auto_qa(r.id,ss,nn,c.solicitud->>'motivo','reembolso',(c.solicitud->>'fecha_aviso')::date);
 monto:=(c.estimacion->>'total_estimado_centavos')::integer;
 if q->>'ok' is distinct from 'true' or monto is null or monto<=0 or monto>=(r.total_centavos) or monto>(h->>'saldo_centavos')::integer
 or (q->>'total_estimado_centavos')::integer is distinct from monto
 or q->'lineas' is distinct from c.estimacion->'lineas'
 or q->'previos' is distinct from c.estimacion->'previos'
 then return fail||jsonb_build_object('error','La estimación o el historial cambiaron. Requiere revisión.'); end if;
 if f.solicitud_id is not null then
  if f.importe_centavos<>monto or f.orden_id<>orden then return fail||jsonb_build_object('error','Intención no conciliada.'); end if;
  return jsonb_build_object('ok',true,'ambiente','prueba','solicitud_id',p_id,'reserva_id',f.reserva_id,'orden_id',f.orden_id,'importe_centavos',f.importe_centavos,'precio_reserva_centavos',f.precio_reserva_centavos,'tipo',f.tipo,'estado',f.estado,'enviar',false,'previos',h->'previos','pagado_mp_centavos',f.pagado_mp_centavos,'mensualidades_mp',f.mensualidades_mp,'transaccion_mp_id',f.transaccion_mp_id,'reembolso_mp_centavos',f.reembolso_mp_centavos);
 end if;
 if p_accion='iniciar' then
  insert into public.hila_reembolsos_qa(solicitud_id,reserva_id,orden_id,importe_centavos,operador,tipo,precio_reserva_centavos) values(p_id,r.id,orden,monto,u,'parcial',r.total_centavos);
 end if;
 return jsonb_build_object('ok',true,'ambiente','prueba','solicitud_id',p_id,'reserva_id',r.id,'orden_id',orden,'importe_centavos',monto,'precio_reserva_centavos',r.total_centavos,'tipo','parcial','estado',case when p_accion='iniciar' then 'solicitado' else 'elegible' end,'enviar',p_accion='iniciar','previos',h->'previos');
end $$;

create or replace function public.hila_aplicar_parcial_interno_qa(p_id uuid,p_operador uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare f public.hila_reembolsos_qa; r public.reservas; c public.hila_cancelaciones_qa; h jsonb; q jsonb; ss uuid[]; nn integer[]; n integer; lugares integer;
 fail jsonb:=jsonb_build_object('ok',false,'ambiente','prueba');
begin
 perform public.hila_checkout_qa_bloquear();
 select * into f from public.hila_reembolsos_qa where solicitud_id=p_id for update;
 if f.solicitud_id is null or f.tipo<>'parcial' or f.estado<>'confirmado' or f.confirmado_en is null or f.referencia_reembolso is null or f.reembolso_mp_centavos is distinct from f.importe_centavos then return fail||jsonb_build_object('error','Devolución parcial QA no confirmada.'); end if;
 select * into r from public.reservas where id=f.reserva_id for update;
 if r.id is null or not r.es_prueba or r.total_centavos<>f.precio_reserva_centavos then return fail||jsonb_build_object('error','Reserva no conciliada.'); end if;
 select * into c from public.hila_cancelaciones_qa where id=p_id;
 if c.reserva_id is distinct from r.id then return fail||jsonb_build_object('error','Solicitud no conciliada.'); end if;
 if f.aplicado_en is not null then
  if f.lugares_liberados is distinct from (select count(*)::integer from public.hila_cupos_cancelados_qa k where k.solicitud_id=p_id) then raise exception 'Cupos históricos no conciliados'; end if;
  return jsonb_build_object('ok',true,'ambiente','prueba','lugares_liberados',f.lugares_liberados,'reintento',true,'tipo','parcial');
 end if;
 if not exists(select 1 from public.hila_reembolsos_qa x where x.reserva_id=r.id and x.aplicado_en is not null) then
  q:=public.hila_aplicar_parcial_primero_qa(p_id,p_operador);
  if q->>'ok'='true' then update public.hila_cancelaciones_qa set estado='resuelta' where id=p_id; end if;
  return q;
 end if;
 if c.estado<>'pendiente_revision' or c.estimacion->>'sucesivo' is distinct from 'true' or c.solicitud->>'solucion' is distinct from 'reembolso'
 or r.estado<>'pagada' or (select count(*) from public.pagos p where p.reserva_id=r.id)<>1
 or not exists(select 1 from public.pagos p where p.reserva_id=r.id and p.estado='aprobado' and p.referencia_proveedor=f.orden_id and p.monto_centavos=r.total_centavos and p.verificado_en is not null)
 then return fail||jsonb_build_object('error','Solicitud o pago no conciliados.'); end if;
 h:=public.hila_sucesivo_base_qa(r.id);
 if h->>'ok' is distinct from 'true' then return h; end if;
 if h->'previos' is distinct from c.estimacion->'previos' or exists(select 1 from jsonb_array_elements(h->'previos') l where l->>'transaccion' is distinct from f.transaccion_mp_id or (l->>'pagado')::integer is distinct from f.pagado_mp_centavos or (l->>'meses')::integer is distinct from f.mensualidades_mp)
 then return fail||jsonb_build_object('error','Historial del proveedor no coincide.'); end if;
 select array_agg(v::uuid) into ss from jsonb_array_elements_text(c.solicitud->'salidas') v;
 select array_agg(v::integer) into nn from jsonb_array_elements_text(c.solicitud->'numeros') v;
 q:=public.hila_sucesivo_paso_qa(h->'activos',ss,nn,c.solicitud->>'motivo',(c.solicitud->>'fecha_aviso')::date);
 lugares:=(q->>'lugares_afectados')::integer;
 if q->>'ok' is distinct from 'true' or (q->>'total_estimado_centavos')::integer is distinct from f.importe_centavos
 or (c.estimacion->>'total_estimado_centavos')::integer is distinct from f.importe_centavos
 or q->'lineas' is distinct from c.estimacion->'lineas'
 or lugares is distinct from (c.estimacion->>'lugares_afectados')::integer
 then return fail||jsonb_build_object('error','Importe o lugares no conciliados.'); end if;
 insert into public.hila_cupos_cancelados_qa(reserva_id,salida_id,numero,solicitud_id) select r.id,salida,numero,p_id from unnest(ss) s(salida) cross join unnest(nn) p(numero);
 get diagnostics n=row_count;
 if n<>lugares then raise exception 'Cupos no coinciden'; end if;
 update public.participantes p set cancelado_qa=true where p.reserva_id=r.id and not p.cancelado_qa and not exists(select 1 from jsonb_array_elements(q->'restantes') l where (l->>'participante')::integer=p.numero);
 update public.hila_reembolsos_qa set aplicado_en=clock_timestamp(),aplicado_por=p_operador,lugares_liberados=lugares where solicitud_id=p_id;
 update public.hila_cancelaciones_qa set estado='resuelta' where id=p_id;
 if jsonb_array_length(q->'restantes')=0 then
  if (q->>'saldo_posterior_centavos')::integer<>0 or (h->>'devuelto_centavos')::bigint+f.importe_centavos<>r.total_centavos then raise exception 'Cierre monetario no conciliado'; end if;
  update public.pagos set estado='reembolsado' where reserva_id=r.id and referencia_proveedor=f.orden_id and estado='aprobado';
  get diagnostics n=row_count; if n<>1 then raise exception 'Pago no cerrado'; end if;
  update public.reservas set estado='reembolsada' where id=r.id and es_prueba and estado='pagada';
  get diagnostics n=row_count; if n<>1 then raise exception 'Reserva no cerrada'; end if;
 end if;
 return jsonb_build_object('ok',true,'ambiente','prueba','lugares_liberados',lugares,'reintento',false,'tipo','parcial');
end $$;
create or replace function public.hila_manager_cancelacion_contexto_qa(p_reserva_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r public.reservas; salidas jsonb; personas jsonb; casos jsonb; h jsonb; acumulado bigint;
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
 select coalesce(sum(f.importe_centavos),0) into acumulado from public.hila_reembolsos_qa f where f.reserva_id=r.id and f.estado='confirmado' and f.aplicado_en is not null;
 if r.estado='pagada' and acumulado>0 and not exists(select 1 from public.hila_reembolsos_qa f where f.reserva_id=r.id and f.aplicado_en is null) then h:=public.hila_sucesivo_base_qa(r.id); end if;
 return jsonb_build_object('reembolsos_sucesivos_qa',coalesce(h->>'ok'='true',false),'devuelto_centavos',acumulado,'saldo_hila_centavos',r.total_centavos-acumulado,'ok',true,'ambiente','prueba','total_centavos',r.total_centavos,'orden_id',(select i.orden_id from public.intentos_checkout_qa i where i.id=r.id and i.confirmado_en is not null),'estado_reserva',r.estado,'reembolsos_parciales_qa',true,'aplicar_cupos_parciales_qa',true,'cancelacion_por_experiencia_qa',true,'fecha_pago',(r.pagada_en at time zone 'America/Mexico_City')::date,'hoy',(now() at time zone 'America/Mexico_City')::date,'salidas',salidas,'participantes',personas,'casos',casos);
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
 select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'orden_id',r.orden_id,'nombre_organizador',(select nullif(btrim(concat_ws(' ',p.nombre,p.apellido)),'') from public.participantes p where p.reserva_id=r.id and p.numero=1 and p.estado='completado'),'cantidad',r.cantidad,'total_centavos',r.total_centavos,'pagada_en',r.pagada_en,'estado',r.estado,'cantidad_activa',(select count(*) from public.participantes p where p.reserva_id=r.id and not p.cancelado_qa),'reembolso_parcial_centavos',coalesce((select sum(f.importe_centavos) from public.hila_reembolsos_qa f where f.reserva_id=r.id and f.tipo='parcial' and f.estado='confirmado' and f.aplicado_en is not null),0),
  'experiencias',(select coalesce(jsonb_agg(jsonb_build_object('salida_id',s.id,'nombre',e.nombre,'fecha',s.fecha_salida,'lugares_activos',case when r.estado='reembolsada' then 0 else d.cantidad-public.hila_cantidad_cancelada_qa(d.reserva_id,d.salida_id) end,'lugares_originales',d.cantidad) order by s.fecha_salida,e.nombre),'[]'::jsonb) from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id where d.reserva_id=r.id),
  'participantes',(select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'numero',p.numero,'estado',case when p.cancelado_qa then 'cancelado' else p.estado end,'salidas_canceladas',array(select k.salida_id from public.hila_cupos_cancelados_qa k where k.reserva_id=p.reserva_id and k.numero=p.numero order by k.salida_id),'experiencias_canceladas',array(select e2.nombre from public.hila_cupos_cancelados_qa k join public.salidas s2 on s2.id=k.salida_id join public.experiencias e2 on e2.id=s2.experiencia_id where k.reserva_id=p.reserva_id and k.numero=p.numero order by s2.fecha_salida,e2.nombre)) order by p.numero),'[]'::jsonb) from public.participantes p where p.reserva_id=r.id),
  'correos_enviados',(select count(*) from public.correos_qa c where c.reserva_id=r.id and c.estado='enviado')
 ) order by r.pagada_en desc,r.id),'[]'::jsonb) into rows from recientes r;
 with elegibles as (
  select r.id,(select count(*) from public.participantes p where p.reserva_id=r.id and not p.cancelado_qa) as cantidad,r.total_centavos-coalesce((select sum(f.importe_centavos) from public.hila_reembolsos_qa f where f.reserva_id=r.id and f.tipo='parcial' and f.estado='confirmado' and f.aplicado_en is not null),0) as total_centavos from public.reservas r join public.intentos_checkout_qa i on i.id=r.id and i.confirmado_en is not null
  where r.es_prueba and r.estado='pagada' and exists(select 1 from public.pagos p where p.reserva_id=r.id and p.estado='aprobado' and p.verificado_en is not null and p.referencia_proveedor=i.orden_id and p.monto_centavos=r.total_centavos)
 )
 select jsonb_build_object('reservas',count(*),'total_centavos',coalesce(sum(e.total_centavos),0),'lugares',coalesce(sum(e.cantidad),0),
 'completados',(select count(*) from public.participantes p join elegibles v on v.id=p.reserva_id where p.estado='completado' and not p.cancelado_qa)) into stats from elegibles e;
 return jsonb_build_object('ok',true,'ambiente','prueba','metricas',stats,'reservas',rows);
end $$;
revoke all on function public.hila_aplicar_parcial_interno_qa(uuid,uuid) from public,anon,authenticated,service_role;
revoke all on function public.hila_manager_reembolso_preparar_qa(uuid,text),public.hila_manager_cancelacion_contexto_qa(uuid),public.hila_manager_panel_qa() from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_reembolso_preparar_qa(uuid,text),public.hila_manager_cancelacion_contexto_qa(uuid),public.hila_manager_panel_qa() to authenticated;
-- Prueba determinista sin comprar, devolver, modificar cupos ni requerir datos de ejemplo.
do $$
declare a jsonb; q jsonb; v jsonb; x uuid:='00000000-0000-0000-0000-000000000001'; y uuid:='00000000-0000-0000-0000-000000000002'; fecha date:='2027-01-01';
begin
 a:=jsonb_build_array(
 jsonb_build_object('salida_id',x,'participante',1,'nombre','A','fecha','2027-04-02','bruto',580000,'pagado_centavos',551000),
 jsonb_build_object('salida_id',x,'participante',2,'nombre','A','fecha','2027-04-02','bruto',580000,'pagado_centavos',551000),
 jsonb_build_object('salida_id',y,'participante',1,'nombre','B','fecha','2027-04-09','bruto',510000,'pagado_centavos',484500),
 jsonb_build_object('salida_id',y,'participante',2,'nombre','B','fecha','2027-04-09','bruto',510000,'pagado_centavos',484500));
 q:=public.hila_sucesivo_paso_qa(a,array[x],array[1],'cliente',fecha);
 if q->>'ok' is distinct from 'true' or (q->>'total_estimado_centavos')::integer is distinct from 525500 or (q->>'saldo_posterior_centavos')::integer is distinct from 1545500 then raise exception 'Primer reembolso no coincide'; end if;
 a:=q->'restantes';
 q:=public.hila_sucesivo_paso_qa(a,array[x],array[1],'cliente',fecha);
 if q->>'ok' is distinct from 'false' then raise exception 'Lugar ya cancelado admitido'; end if;
 q:=public.hila_sucesivo_paso_qa(a,array[y],array[1],'cliente',fecha);
 if q->>'ok' is distinct from 'true' or (q->>'total_estimado_centavos')::integer is distinct from 510000 or (q->>'saldo_posterior_centavos')::integer is distinct from 1035500 then raise exception 'Segundo reembolso no coincide'; end if;
 a:=q->'restantes';
 q:=public.hila_sucesivo_paso_qa(a,array[x,y],array[2],'cliente',fecha);
 if q->>'ok' is distinct from 'true' or (q->>'total_estimado_centavos')::integer is distinct from 1035500 or jsonb_array_length(q->'restantes')<>0 then raise exception 'Cierre acumulado no coincide'; end if;
 for v in select public.hila_sucesivo_base_qa(r.id) from public.reservas r where r.es_prueba and r.estado='pagada' and exists(select 1 from public.hila_reembolsos_qa f where f.reserva_id=r.id and f.tipo='parcial' and f.aplicado_en is not null) loop
  if v->>'ok' is distinct from 'true' then raise exception 'Historial no conciliado en muestra QA: %',v->>'error'; end if;
 end loop;
 perform public.hila_checkout_qa_bloquear();
end $$;

-- Prueba transaccional sobre una reserva parcial real de QA: se revierte por completo.
do $$
declare r public.reservas; h jsonb; q jsonb; v jsonb; u uuid; sid uuid; salida uuid; numero integer; importe integer; fecha date; orden text; ref text; cantidad integer; pasos integer:=0; original_estado text;
begin
 select a.* into r from public.reservas a where a.es_prueba and a.estado='pagada'
 and exists(select 1 from public.hila_reembolsos_qa f where f.reserva_id=a.id and f.tipo='parcial' and f.aplicado_en is not null)
 and not exists(select 1 from public.hila_reembolsos_qa f where f.reserva_id=a.id and f.aplicado_en is null)
 and not exists(select 1 from public.hila_cancelaciones_qa c where c.reserva_id=a.id and c.estado='pendiente_revision')
 and (public.hila_sucesivo_base_qa(a.id)->>'ok')='true'
 order by a.pagada_en desc limit 1;
 if r.id is null then raise exception 'No existe reserva parcial conciliada para regresión. No se instaló el cambio.'; end if;
 select f.operador into u from public.hila_reembolsos_qa f where f.reserva_id=r.id and f.aplicado_en is not null limit 1;
 select i.orden_id into orden from public.intentos_checkout_qa i where i.id=r.id;
 select count(*)::integer into cantidad from public.hila_cupos_cancelados_qa k where k.reserva_id=r.id;
 fecha:=(r.pagada_en at time zone 'America/Mexico_City')::date;
 begin
  loop
   h:=public.hila_sucesivo_base_qa(r.id);
   if h->>'ok' is distinct from 'true' then raise exception 'Regresión: historial no válido: %',h->>'error'; end if;
   if jsonb_array_length(h->'activos')<1 then raise exception 'Regresión sin lugares disponibles'; end if;
   salida:=(h->'activos'->0->>'salida_id')::uuid;
   numero:=(h->'activos'->0->>'participante')::integer;
   q:=public.hila_cancelacion_calcular_auto_qa(r.id,array[salida],array[numero],'cliente','reembolso',fecha);
   if q->>'ok' is distinct from 'true' then raise exception 'Regresión: estimación: %',q->>'error'; end if;
   importe:=(q->>'total_estimado_centavos')::integer;
   if importe<=0 or importe>(h->>'saldo_centavos')::integer then raise exception 'Regresión sobrepasa saldo'; end if;
   sid:=gen_random_uuid(); ref:='REFQASIM'||upper(replace(sid::text,'-',''));
   insert into public.hila_cancelaciones_qa(id,reserva_id,operador,solicitud,estimacion)
   values(sid,r.id,u,jsonb_build_object('salidas',jsonb_build_array(salida),'numeros',jsonb_build_array(numero),'motivo','cliente','solucion','reembolso','fecha_aviso',fecha),q);
   insert into public.hila_reembolsos_qa(solicitud_id,reserva_id,orden_id,importe_centavos,operador,tipo,precio_reserva_centavos,estado,referencia_reembolso,confirmado_en,pagado_mp_centavos,mensualidades_mp,transaccion_mp_id,reembolso_mp_centavos)
   values(sid,r.id,orden,importe,u,'parcial',r.total_centavos,'confirmado',ref,clock_timestamp(),(h->'previos'->0->>'pagado')::integer,(h->'previos'->0->>'meses')::integer,h->'previos'->0->>'transaccion',importe);
   v:=public.hila_aplicar_parcial_interno_qa(sid,u);
   if v->>'ok' is distinct from 'true' or (v->>'lugares_liberados')::integer is distinct from 1 then raise exception 'Regresión: aplicación: %',v->>'error'; end if;
   pasos:=pasos+1;
   if pasos>24 or (select count(*) from public.hila_cupos_cancelados_qa k where k.reserva_id=r.id)<>cantidad+pasos then raise exception 'Regresión: cupos duplicados'; end if;
   v:=public.hila_aplicar_parcial_interno_qa(sid,u);
   if v->>'reintento' is distinct from 'true' or (select count(*) from public.hila_cupos_cancelados_qa k where k.reserva_id=r.id)<>cantidad+pasos then raise exception 'Regresión: idempotencia'; end if;
   if (q->>'saldo_posterior_centavos')::integer=0 then
    if not exists(select 1 from public.reservas a where a.id=r.id and a.estado='reembolsada')
    or not exists(select 1 from public.pagos p where p.reserva_id=r.id and p.estado='reembolsado')
    or exists(select 1 from public.participantes p where p.reserva_id=r.id and not p.cancelado_qa)
    or (select sum(f.importe_centavos) from public.hila_reembolsos_qa f where f.reserva_id=r.id and f.aplicado_en is not null) is distinct from r.total_centavos::bigint
    then raise exception 'Regresión: cierre no conciliado'; end if;
    exit;
   end if;
  end loop;
  raise exception using errcode='H2901',message='Regresión correcta, revertir simulaciones.';
 exception when sqlstate 'H2901' then null;
 end;
 if (select count(*) from public.hila_cupos_cancelados_qa k where k.reserva_id=r.id)<>cantidad or exists(select 1 from public.hila_reembolsos_qa f where f.referencia_reembolso like 'REFQASIM%') or not exists(select 1 from public.reservas a where a.id=r.id and a.estado='pagada')
 then raise exception 'Regresión no revertida'; end if;
 if has_function_privilege('anon','public.hila_manager_reembolso_preparar_qa(uuid,text)','EXECUTE') or has_function_privilege('authenticated','public.hila_sucesivo_base_qa(uuid)','EXECUTE') or has_function_privilege('authenticated','public.hila_reembolso_resultado_fin_qa(uuid,text,integer,text,text,integer)','EXECUTE') then raise exception 'Permisos QA inesperados'; end if;
 perform public.hila_checkout_qa_bloquear();
end $$;

commit;
select 'Reembolsos sucesivos QA: controles instalados. Sin dinero real.' as resultado,(select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
