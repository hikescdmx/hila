-- HILA PROD 018 | Consulta asistida de comisión original desde reportes oficiales.
-- No devuelve dinero, altera precios ni programa reportes. Mantiene respaldo manual.
begin;
do $preflight$
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and not ventas_habilitadas)
 or to_regclass('public.hila_saldos_prod') is null or to_regclass('public.hila_comisiones_cancelacion_prod') is null then
  raise exception 'Instalar en HILA-prod con ventas cerradas y cancelaciones instaladas';
 end if;
end $preflight$;
create table public.hila_comisiones_reporte_prod(
 reserva_id uuid primary key references public.reservas(id),
 estado text not null check(estado in ('solicitando','pendiente','revision','verificado')),
 reporte_id uuid,
 operacion text unique check(operacion is null or operacion ~ '^[0-9]{1,20}$'),
 importe_centavos integer check(importe_centavos>=0),
 creado_en timestamptz not null default clock_timestamp(),
 actualizado_en timestamptz not null default clock_timestamp(),
 check(estado<>'pendiente' or reporte_id is not null),
 check(estado<>'verificado' or (reporte_id is not null and operacion is not null and importe_centavos is not null))
);
alter table public.hila_comisiones_reporte_prod enable row level security;
revoke all on public.hila_comisiones_reporte_prod from public,anon,authenticated,service_role;
-- Sólo Edge autorizada. Una solicitud de reporte por reserva; sin reintento de POST incierto.
-- No se almacena el reporte ni datos personales de terceros, sólo la comisión y evidencia.
create function public.hila_comision_reporte_prod(p_reserva_id uuid,p_accion text,p_reporte_id uuid default null,p_operacion text default null,p_importe integer default null)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare r public.reservas%rowtype; i public.hila_checkout_intentos%rowtype; p public.pagos%rowtype; j public.hila_comisiones_reporte_prod%rowtype; inicio date; fin date; reclamado boolean:=false;
begin
 if p_accion is null or p_accion not in ('consultar','reclamar','asociar','revision','verificar') then raise exception 'Accion invalida'; end if;
 select * into r from public.reservas where id=p_reserva_id and estado in ('pagada','cancelada','reembolsada') for update;
 if not found then raise exception 'Reserva no conciliada'; end if;
 select * into strict i from public.hila_checkout_intentos where reserva_id=r.id and estado='confirmado';
 select * into strict p from public.pagos where reserva_id=r.id and orden_proveedor=i.orden_id and estado in ('aprobado','reembolsado') and verificado_en is not null and monto_centavos=r.total_centavos;
 if i.referencia_externa is distinct from 'hila-prod-'||i.id::text or p.moneda<>'MXN' or p.mensualidades is null or r.pagada_en is null then raise exception 'Datos de cobro no conciliados'; end if;
 inicio:=(i.creado_en at time zone 'America/Mexico_City')::date;fin:=(r.pagada_en at time zone 'America/Mexico_City')::date;
 if fin<inicio or fin-inicio>7 then raise exception 'Rango de reporte requiere revision'; end if;
 select * into j from public.hila_comisiones_reporte_prod where reserva_id=r.id for update;
 if j.estado='solicitando' and j.creado_en<clock_timestamp()-interval '2 minutes' then
  update public.hila_comisiones_reporte_prod set estado='revision',actualizado_en=clock_timestamp() where reserva_id=r.id returning * into j;
 end if;
 if p_accion='reclamar' and j.reserva_id is null then
  insert into public.hila_comisiones_reporte_prod(reserva_id,estado) values(r.id,'solicitando') returning * into j;reclamado:=true;
 elsif p_accion='asociar' then
  if j.estado is distinct from 'solicitando' or p_reporte_id is null then raise exception 'Solicitud de reporte incompatible'; end if;
  update public.hila_comisiones_reporte_prod set estado='pendiente',reporte_id=p_reporte_id,actualizado_en=clock_timestamp() where reserva_id=r.id returning * into j;
 elsif p_accion='revision' and j.estado in ('solicitando','pendiente') then
  update public.hila_comisiones_reporte_prod set estado='revision',actualizado_en=clock_timestamp() where reserva_id=r.id returning * into j;
 elsif p_accion='verificar' then
  if j.estado='verificado' then
   if j.reporte_id is distinct from p_reporte_id or j.operacion is distinct from p_operacion or j.importe_centavos is distinct from p_importe then raise exception 'Evidencia diferente'; end if;
  else
   if j.estado is distinct from 'pendiente' or j.reporte_id is distinct from p_reporte_id or p_operacion is null or p_operacion !~ '^[0-9]{1,20}$' or p_importe is null or p_importe<0 or p_importe>r.total_centavos then raise exception 'Evidencia incompatible'; end if;
   if exists(select 1 from public.hila_comisiones_cancelacion_prod where reserva_id=r.id and importe_centavos<>p_importe) then
    update public.hila_comisiones_reporte_prod set estado='revision',actualizado_en=clock_timestamp() where reserva_id=r.id returning * into j;
   else
    update public.hila_comisiones_reporte_prod set estado='verificado',operacion=p_operacion,importe_centavos=p_importe,actualizado_en=clock_timestamp() where reserva_id=r.id returning * into j;
   end if;
  end if;
 end if;
 return jsonb_build_object('ok',true,'ambiente','produccion','estado',coalesce(j.estado,'nuevo'),'enviar',reclamado,'reporte_id',j.reporte_id,'referencia',i.referencia_externa,'total_centavos',r.total_centavos,'mensualidades',p.mensualidades,
 'desde',to_char(((inicio::timestamp at time zone 'America/Mexico_City') at time zone 'UTC'),'YYYY-MM-DD"T"HH24:MI:SS.MS"+00:00"'),
 'hasta',to_char((((fin+1)::timestamp at time zone 'America/Mexico_City')-interval '1 millisecond') at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"+00:00"'),
 'importe_centavos',j.importe_centavos,'evidencia',case when j.estado='verificado' then 'Reporte MP · operacion '||j.operacion else null end);
end $fn$;
revoke all on function public.hila_comision_reporte_prod(uuid,text,uuid,text,integer) from public,anon,authenticated,service_role;
grant execute on function public.hila_comision_reporte_prod(uuid,text,uuid,text,integer) to service_role;
-- La prueba automática es prioritaria cuando existe. Una comisión manual anterior
-- se conserva; si hay discrepancia no se cambia la evidencia ni el reembolso.
create or replace function public.hila_cancelacion_cotizar_interno_prod(p_reserva_id uuid,p_salidas uuid[],p_numeros integer[],p_motivo text,p_fecha date,p_comision integer,p_evidencia text,p_solucion text)
returns jsonb language plpgsql stable set search_path='' as $fn$
declare r public.reservas%rowtype; activos jsonb; anterior public.hila_cancelaciones_prod%rowtype; q jsonb; devuelto bigint; retenido bigint; fee bigint:=0; registrada public.hila_comisiones_cancelacion_prod%rowtype; prueba public.hila_comisiones_reporte_prod%rowtype; hoy date:=(now() at time zone 'America/Mexico_City')::date;
begin
 select * into r from public.reservas where id=p_reserva_id and estado='pagada';
 if not found or not exists(select 1 from public.hila_checkout_intentos i join public.pagos p on p.reserva_id=i.reserva_id and p.orden_proveedor=i.orden_id where i.reserva_id=r.id and i.estado='confirmado' and p.estado='aprobado' and p.verificado_en is not null and p.monto_centavos=r.total_centavos)
 or (select count(*) from public.pagos where reserva_id=r.id)<>1
 then return jsonb_build_object('ok',false,'error','Compra no conciliada o no activa.'); end if;
 if p_fecha is null or p_fecha>hoy or p_fecha<(r.pagada_en at time zone 'America/Mexico_City')::date then return jsonb_build_object('ok',false,'error','Fecha de aviso fuera del periodo valido.'); end if;
 if exists(select 1 from public.hila_cancelaciones_prod where reserva_id=r.id and estado in ('preparado','solicitado')) then return jsonb_build_object('ok',false,'error','Resuelve la solicitud pendiente antes de iniciar otra.'); end if;
 select * into anterior from public.hila_cancelaciones_prod where reserva_id=r.id and estado='aplicado' order by aplicado_en desc,id desc limit 1;
 if found then
 activos:=anterior.estimacion->'restantes';
 if p_fecha<(anterior.solicitud->>'fecha_aviso')::date then return jsonb_build_object('ok',false,'error','La fecha precede a una cancelacion aplicada; revisar manualmente.'); end if;
 else
 with a as (select d.salida_id,s.fecha_salida as fecha,e.nombre,p.numero as participante,d.precio_unitario_centavos::bigint as bruto
 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id cross join public.participantes p where d.reserva_id=r.id and p.reserva_id=r.id),
 b as(select *,sum(bruto) over(order by salida_id,participante rows unbounded preceding) as acum from a)
 select coalesce(jsonb_agg(jsonb_build_object('salida_id',salida_id,'participante',participante,'nombre',nombre,'fecha',fecha,'bruto',bruto,'pagado_centavos',bruto-round(acum*r.descuento_pct/100)+round((acum-bruto)*r.descuento_pct/100)) order by salida_id,participante),'[]') into activos from b;
 if (select sum((x->>'bruto')::bigint) from jsonb_array_elements(activos) x) is distinct from r.subtotal_centavos::bigint then raise exception 'Subtotal original no concilia'; end if;
 end if;
 select coalesce(sum(importe_centavos),0),coalesce(sum((estimacion->>'penalizacion_centavos')::bigint+(estimacion->>'comision_centavos')::bigint),0) into devuelto,retenido from public.hila_cancelaciones_prod where reserva_id=r.id and estado='aplicado';
 if jsonb_array_length(activos)<>(select count(*) from public.hila_lugares where reserva_id=r.id and estado='activo')
 or exists(select 1 from jsonb_array_elements(activos) x where not exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.estado='activo' and l.salida_id=(x->>'salida_id')::uuid and l.numero=(x->>'participante')::integer))
 or coalesce((select sum((x->>'pagado_centavos')::bigint) from jsonb_array_elements(activos) x),0)+devuelto+retenido<>r.total_centavos
 then raise exception 'Inventario o saldo requiere conciliacion'; end if;
 q:=public.hila_cancelacion_paso_prod(activos,p_salidas,p_numeros,p_motivo,p_fecha,p_solucion);
 if q->>'ok' is distinct from 'true' then return q; end if;
 -- Only the documented original payment fee, apportioned in cents by original paid places.
 if p_solucion='reembolso' and p_motivo='cliente' and exists(select 1 from jsonb_array_elements(q->'lineas') x where (x->>'dias')::integer>=15) then
 select * into prueba from public.hila_comisiones_reporte_prod where reserva_id=r.id and estado='verificado';
 if found then
  if p_comision is not null and p_comision<>prueba.importe_centavos then return jsonb_build_object('ok',false,'error','La comision verificada por Mercado Pago no coincide.'); end if;
  p_comision:=prueba.importe_centavos;p_evidencia:='Reporte MP · operacion '||prueba.operacion;
 end if;
 select * into registrada from public.hila_comisiones_cancelacion_prod where reserva_id=r.id;
 if found then
  if p_comision is not null and p_comision<>registrada.importe_centavos then return jsonb_build_object('ok',false,'error','La comision original ya esta registrada y no se puede cambiar.'); end if;
  p_comision:=registrada.importe_centavos; p_evidencia:=registrada.evidencia;
 end if;
 if p_comision is null or p_comision<0 or p_comision>r.total_centavos or p_evidencia is null or char_length(btrim(p_evidencia)) not between 4 and 150
 then return jsonb_build_object('ok',false,'error','Ingresa la comision original real verificada y su referencia; 0 solo si verificaste que no corresponde cargo.'); end if;
 with raw as(select d.salida_id,p.numero,d.precio_unitario_centavos::numeric as bruto from public.detalle_reserva d cross join public.participantes p where d.reserva_id=r.id and p.reserva_id=r.id),
 ac as(select *,sum(bruto) over(order by salida_id,numero rows unbounded preceding) as acum from raw),
 net as(select *,bruto-round(acum*r.descuento_pct/100)+round((acum-bruto)*r.descuento_pct/100) as importe from ac),
 na as(select *,sum(importe) over(order by salida_id,numero rows unbounded preceding) as total_acum from net)
 select coalesce(sum(round(total_acum*p_comision/r.total_centavos)-round((total_acum-importe)*p_comision/r.total_centavos)),0)::bigint into fee
 from na where exists(select 1 from jsonb_array_elements(q->'lineas') x where (x->>'salida_id')::uuid=na.salida_id and (x->>'participante')::integer=na.numero and (x->>'dias')::integer>=15);
 fee:=least(fee,(q->>'total_estimado_centavos')::bigint);
 end if;
 return q||jsonb_build_object('fecha_calculo',hoy,'fecha_aviso',p_fecha,'devuelto_previo_centavos',devuelto,
 'comision_centavos',fee,'comision_original_centavos',case when p_solucion='reembolso' and p_motivo='cliente' and exists(select 1 from jsonb_array_elements(q->'lineas') x where (x->>'dias')::integer>=15) then p_comision else null end,
 'comision_evidencia',case when p_solucion='reembolso' and p_motivo='cliente' and exists(select 1 from jsonb_array_elements(q->'lineas') x where (x->>'dias')::integer>=15) then p_evidencia else null end,
 'total_estimado_centavos',(q->>'total_estimado_centavos')::bigint-fee,'saldo_posterior_centavos',r.total_centavos-devuelto-(q->>'total_estimado_centavos')::bigint+fee);
end $fn$;

create or replace function public.hila_manager_cancelacion_contexto_prod(p_reserva_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare r public.reservas%rowtype; q jsonb; pago public.pagos%rowtype; v bigint;
begin
 perform public.hila_cancelacion_autorizar_prod();
 q:=public.hila_manager_asistencia_prod(p_reserva_id);
 if q->>'ok' is distinct from 'true' then return q; end if;
 select * into strict r from public.reservas where id=p_reserva_id;
 select * into strict pago from public.pagos where reserva_id=r.id;
 select coalesce(sum(importe_centavos),0) into v from public.hila_cancelaciones_prod where reserva_id=r.id and estado='aplicado';
 return q||jsonb_build_object('total_centavos',r.total_centavos,'orden_id',pago.orden_proveedor,'pagado_cliente_centavos',pago.pagado_cliente_centavos,'mensualidades',pago.mensualidades,'fecha_pago',(r.pagada_en at time zone 'America/Mexico_City')::date,'hoy',(now() at time zone 'America/Mexico_City')::date,'devuelto_centavos',v,'saldo_hila_centavos',r.total_centavos-v,'casos',public.hila_cancelaciones_historial_prod(r.id),'comision_automatica',(select jsonb_build_object('importe_centavos',importe_centavos,'evidencia','Reporte MP · operacion '||operacion) from public.hila_comisiones_reporte_prod where reserva_id=r.id and estado='verificado'),'comision_registrada',(select jsonb_build_object('importe_centavos',importe_centavos,'evidencia',evidencia) from public.hila_comisiones_cancelacion_prod where reserva_id=r.id));
end $fn$;

do $regresion$
begin
 if has_table_privilege('authenticated','public.hila_comisiones_reporte_prod','SELECT,INSERT,UPDATE,DELETE')
 or has_table_privilege('service_role','public.hila_comisiones_reporte_prod','SELECT,INSERT,UPDATE,DELETE')
 or has_function_privilege('anon','public.hila_comision_reporte_prod(uuid,text,uuid,text,integer)','EXECUTE')
 or has_function_privilege('authenticated','public.hila_comision_reporte_prod(uuid,text,uuid,text,integer)','EXECUTE')
 or not has_function_privilege('service_role','public.hila_comision_reporte_prod(uuid,text,uuid,text,integer)','EXECUTE')
 then raise exception 'Permisos de reporte incompatibles'; end if;
end $regresion$;
commit;
select 'HILA PROD: consulta de comision por reporte instalada' as resultado,(select count(*) from public.hila_comisiones_reporte_prod) as consultas;
