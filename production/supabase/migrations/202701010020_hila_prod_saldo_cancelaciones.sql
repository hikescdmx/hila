-- HILA PROD 020 | Integración de cancelación por fuentes, emisión y notificación.
-- Instalación en una transacción con ventas y saldo cerrados.
begin;
do $preflight$
declare nm text; n integer;
begin
 perform 1 from public.hila_configuracion where id and ambiente='produccion' and not ventas_habilitadas and not saldos_habilitados for update;
 if not found or to_regclass('public.hila_saldo_restituciones_prod') is null
 or exists(select 1 from public.hila_saldos_prod)
 or exists(select 1 from public.hila_cancelaciones_prod where estado in ('preparado','solicitado'))
 then raise exception 'Requiere 019, ventas/saldo cerrados y sin casos pendientes'; end if;
 select count(*),min(conname) into n,nm from pg_constraint
 where conrelid='public.hila_cancelaciones_prod'::regclass and contype='c'
 and pg_get_constraintdef(oid) like '%pagado_cliente_centavos >= precio_original_centavos%';
 if n<>1 then raise exception 'Restriccion de pago inesperada'; end if;
 execute format('alter table public.hila_cancelaciones_prod drop constraint %I',nm);
end $preflight$;
-- NULL en las nuevas columnas identifica los casos históricos; nunca reescribirlos.
alter table public.hila_cancelaciones_prod add column precio_mp_centavos integer,
 add column reembolso_base_mp_centavos integer,
 add column correo_ultimo_intento timestamptz,
 alter column pago_id drop not null;
alter table public.hila_cancelaciones_prod add constraint hila_cancelacion_pago_fuentes_prod check(
 (precio_mp_centavos is null and reembolso_base_mp_centavos is null and pago_id is not null and pagado_cliente_centavos>=precio_original_centavos)
 or (precio_mp_centavos is not null and precio_mp_centavos between 0 and precio_original_centavos
  and reembolso_base_mp_centavos is not null and reembolso_base_mp_centavos between 0 and precio_mp_centavos
  and pagado_cliente_centavos>=precio_mp_centavos and ((precio_mp_centavos=0)=(pago_id is null))));
alter table public.hila_cancelaciones_prod drop constraint hila_cancelacion_fuente_liquidacion_prod;
alter table public.hila_cancelaciones_prod add constraint hila_cancelacion_fuente_liquidacion_prod check(
 estado<>'aplicado' or case when precio_mp_centavos is null then (
  case when solicitud->>'solucion'='saldo' then importe_centavos>0 and referencia_reembolso is null and importe_mp_centavos=0
  else (importe_centavos=0 and referencia_reembolso is null and importe_mp_centavos=0)
  or (importe_centavos>0 and referencia_reembolso is not null and importe_mp_centavos>=importe_centavos) end)
 else (reembolso_base_mp_centavos=0 and referencia_reembolso is null and importe_mp_centavos=0)
 or (reembolso_base_mp_centavos>0 and referencia_reembolso is not null and importe_mp_centavos>=reembolso_base_mp_centavos)
 end);
create or replace function public.hila_cancelacion_cotizar_interno_prod(p_reserva_id uuid,p_salidas uuid[],p_numeros integer[],p_motivo text,p_fecha date,p_comision integer,p_evidencia text,p_solucion text)
returns jsonb language plpgsql stable set search_path='' as $fn$
declare r public.reservas%rowtype; activos jsonb; anterior public.hila_cancelaciones_prod%rowtype; q jsonb; devuelto bigint; retenido bigint; fee bigint:=0; registrada public.hila_comisiones_cancelacion_prod%rowtype; prueba public.hila_comisiones_reporte_prod%rowtype; saldo integer:=0; efectivo integer; fuentes jsonb; v_bruto_elegible integer; hoy date:=(now() at time zone 'America/Mexico_City')::date;
begin
 select * into r from public.reservas where id=p_reserva_id and estado='pagada';
 if not found or not public.hila_reserva_liquidada_interno_prod(r.id)
 then return jsonb_build_object('ok',false,'error','Compra no conciliada o no activa.'); end if;
 select coalesce((select a.importe_centavos from public.hila_saldo_aplicaciones_prod a join public.hila_checkout_intentos i on i.id=a.intento_id where i.reserva_id=r.id and a.estado='consumido'),0) into saldo;
 efectivo:=r.total_centavos-saldo;
 if (select count(*) from public.pagos where reserva_id=r.id)<>(case when efectivo>0 then 1 else 0 end)
 then return jsonb_build_object('ok',false,'error','Fuentes de pago no conciliadas.'); end if;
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
 if efectivo>0 and p_solucion='reembolso' and p_motivo='cliente' and exists(select 1 from jsonb_array_elements(q->'lineas') x where (x->>'dias')::integer>=15) then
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
 if p_comision is null or p_comision<0 or p_comision>efectivo or p_evidencia is null or char_length(btrim(p_evidencia)) not between 4 and 150
 then return jsonb_build_object('ok',false,'error','Ingresa la comision original real verificada y su referencia; 0 solo si verificaste que no corresponde cargo.'); end if;
 with raw as(select d.salida_id,p.numero,d.precio_unitario_centavos::numeric as bruto from public.detalle_reserva d cross join public.participantes p where d.reserva_id=r.id and p.reserva_id=r.id),
 ac as(select *,sum(bruto) over(order by salida_id,numero rows unbounded preceding) as acum from raw),
 net as(select *,bruto-round(acum*r.descuento_pct/100)+round((acum-bruto)*r.descuento_pct/100) as importe from ac),
 na as(select *,sum(importe) over(order by salida_id,numero rows unbounded preceding) as total_acum from net)
 select coalesce(sum(round(total_acum*p_comision/r.total_centavos)-round((total_acum-importe)*p_comision/r.total_centavos)),0)::bigint into fee
 from na where exists(select 1 from jsonb_array_elements(q->'lineas') x where (x->>'salida_id')::uuid=na.salida_id and (x->>'participante')::integer=na.numero and (x->>'dias')::integer>=15);
 fee:=least(fee,(q->>'total_estimado_centavos')::bigint);
 end if;
 v_bruto_elegible:=(q->>'total_estimado_centavos')::integer;
 if saldo>0 then
  fuentes:=public.hila_saldo_cotizar_fuentes_interno_prod(r.id,v_bruto_elegible,fee::integer,p_solucion,p_motivo,statement_timestamp());
  fee:=(fuentes->>'comision_centavos')::integer;
 else
  fuentes:=jsonb_build_object('reembolso_mp_base_centavos',case when p_solucion='saldo' then 0 else v_bruto_elegible-fee end,
   'saldo_nuevo_centavos',case when p_solucion='saldo' then v_bruto_elegible else 0 end,'saldo_restituido_centavos',0,'saldo_vencido_centavos',0,'saldo_renovado_centavos',0);
 end if;
 return q||fuentes||jsonb_build_object('precio_mp_centavos',efectivo,'saldo_usado_centavos',saldo,'fecha_calculo',hoy,'fecha_aviso',p_fecha,'devuelto_previo_centavos',devuelto,
 'comision_centavos',fee,'comision_original_centavos',case when efectivo>0 and p_solucion='reembolso' and p_motivo='cliente' and exists(select 1 from jsonb_array_elements(q->'lineas') x where (x->>'dias')::integer>=15) then p_comision else null end,
 'comision_evidencia',case when efectivo>0 and p_solucion='reembolso' and p_motivo='cliente' and exists(select 1 from jsonb_array_elements(q->'lineas') x where (x->>'dias')::integer>=15) then p_evidencia else null end,
 'total_estimado_centavos',(q->>'total_estimado_centavos')::bigint-fee,'saldo_posterior_centavos',r.total_centavos-devuelto-(q->>'total_estimado_centavos')::bigint+fee);
end $fn$;

create or replace function public.hila_manager_cancelacion_prod(p_reserva_id uuid,p_salidas uuid[],p_numeros integer[],p_motivo text,p_fecha date,p_id uuid,p_total_esperado integer,p_fecha_calculo date,p_comision integer,p_evidencia text,p_solucion text)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare u uuid; r public.reservas%rowtype; q jsonb; i public.hila_checkout_intentos%rowtype; p public.pagos%rowtype; c public.hila_cancelaciones_prod%rowtype; sol jsonb;
begin
 u:=public.hila_cancelacion_autorizar_prod();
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
 if (p_solucion='saldo' or (q->>'saldo_usado_centavos')::integer>0) and not exists(select 1 from public.hila_configuracion where id and saldos_habilitados)
 then return jsonb_build_object('ok',false,'error','Saldo HILA no habilitado.'); end if;
 if p_solucion='saldo' and p_total_esperado<=0 then return jsonb_build_object('ok',false,'error','No hay saldo para emitir.'); end if;
 if (q->>'total_estimado_centavos')::integer is distinct from p_total_esperado or (q->>'fecha_calculo')::date is distinct from p_fecha_calculo then return jsonb_build_object('ok',false,'error','La estimacion cambio; calcula otra vez.'); end if;
 select * into strict i from public.hila_checkout_intentos where reserva_id=r.id and estado='confirmado';
 if (q->>'precio_mp_centavos')::integer>0 then
 select * into strict p from public.pagos where reserva_id=r.id and estado='aprobado' and orden_proveedor=i.orden_id and monto_centavos=(q->>'precio_mp_centavos')::integer;
 if p.pagado_cliente_centavos is null or p.pagado_cliente_centavos<p.monto_centavos or p.pagado_cliente_centavos>2147483647 then raise exception 'Total financiado no disponible'; end if;
 end if;
 if q->>'comision_original_centavos' is not null then
 insert into public.hila_comisiones_cancelacion_prod(reserva_id,importe_centavos,evidencia,operador_id) values(r.id,(q->>'comision_original_centavos')::integer,q->>'comision_evidencia',u) on conflict(reserva_id) do nothing;
 end if;
 insert into public.hila_cancelaciones_prod(id,reserva_id,operador_id,orden_id,pago_id,referencia_externa,solicitud,estimacion,importe_centavos,precio_original_centavos,pagado_cliente_centavos,mensualidades,precio_mp_centavos,reembolso_base_mp_centavos)
 values(p_id,r.id,u,i.orden_id,p.referencia_proveedor,i.referencia_externa,sol,q,p_total_esperado,r.total_centavos,coalesce(p.pagado_cliente_centavos,0),p.mensualidades,case when p_solucion='saldo' or (q->>'saldo_usado_centavos')::integer>0 then (q->>'precio_mp_centavos')::integer end,case when p_solucion='saldo' or (q->>'saldo_usado_centavos')::integer>0 then (q->>'reembolso_mp_base_centavos')::integer end);
 return jsonb_build_object('ok',true,'ambiente','produccion','id',p_id,'estado','preparado');
end $fn$;

create or replace function public.hila_comision_reporte_prod(p_reserva_id uuid,p_accion text,p_reporte_id uuid default null,p_operacion text default null,p_importe integer default null)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare r public.reservas%rowtype; i public.hila_checkout_intentos%rowtype; p public.pagos%rowtype; j public.hila_comisiones_reporte_prod%rowtype; inicio date; fin date; reclamado boolean:=false;
begin
 if p_accion is null or p_accion not in ('consultar','reclamar','asociar','revision','verificar') then raise exception 'Accion invalida'; end if;
 select * into r from public.reservas where id=p_reserva_id and estado in ('pagada','cancelada','reembolsada') for update;
 if not found then raise exception 'Reserva no conciliada'; end if;
 select * into strict i from public.hila_checkout_intentos where reserva_id=r.id and estado='confirmado';
 select * into strict p from public.pagos where reserva_id=r.id and orden_proveedor=i.orden_id and estado in ('aprobado','reembolsado') and verificado_en is not null and monto_centavos=r.total_centavos-coalesce((select a.importe_centavos from public.hila_saldo_aplicaciones_prod a where a.intento_id=i.id and a.estado='consumido'),0);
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
   if j.estado is distinct from 'pendiente' or j.reporte_id is distinct from p_reporte_id or p_operacion is null or p_operacion !~ '^[0-9]{1,20}$' or p_importe is null or p_importe<0 or p_importe>p.monto_centavos then raise exception 'Evidencia incompatible'; end if;
   if exists(select 1 from public.hila_comisiones_cancelacion_prod where reserva_id=r.id and importe_centavos<>p_importe) then
    update public.hila_comisiones_reporte_prod set estado='revision',actualizado_en=clock_timestamp() where reserva_id=r.id returning * into j;
   else
    update public.hila_comisiones_reporte_prod set estado='verificado',operacion=p_operacion,importe_centavos=p_importe,actualizado_en=clock_timestamp() where reserva_id=r.id returning * into j;
   end if;
  end if;
 end if;
 return jsonb_build_object('ok',true,'ambiente','produccion','estado',coalesce(j.estado,'nuevo'),'enviar',reclamado,'reporte_id',j.reporte_id,'referencia',i.referencia_externa,'total_centavos',p.monto_centavos,'mensualidades',p.mensualidades,
 'desde',to_char(((inicio::timestamp at time zone 'America/Mexico_City') at time zone 'UTC'),'YYYY-MM-DD"T"HH24:MI:SS.MS"+00:00"'),
 'hasta',to_char((((fin+1)::timestamp at time zone 'America/Mexico_City')-interval '1 millisecond') at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"+00:00"'),
 'importe_centavos',j.importe_centavos,'evidencia',case when j.estado='verificado' then 'Reporte MP · operacion '||j.operacion else null end);
end $fn$;

create or replace function public.hila_cancelacion_datos_prod(p_id uuid,p_reclamar boolean)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare c public.hila_cancelaciones_prod%rowtype; prev jsonb; claimed boolean:=false;
begin
 select * into c from public.hila_cancelaciones_prod where id=p_id for update;
 if not found or c.estado='descartado' then return jsonb_build_object('ok',false); end if;
 if p_reclamar and c.estado='preparado' and exists(select 1 from public.hila_configuracion where id and reembolsos_habilitados and politica_cancelacion_prod='comision_real')
 and (c.solicitud->>'solucion'<>'saldo' and coalesce(c.precio_mp_centavos,c.precio_original_centavos)=c.precio_original_centavos
  or exists(select 1 from public.hila_configuracion where id and saldos_habilitados))
 and exists(select 1 from public.hila_manager_usuarios where usuario_id=c.ejecutado_por and activo and reembolsos_autorizados)
 then update public.hila_cancelaciones_prod set estado='solicitado',solicitado_en=clock_timestamp() where id=c.id returning * into c; claimed:=true; end if;
 select coalesce(jsonb_agg(jsonb_build_object('referencia',referencia_reembolso,'importe',importe_mp_centavos) order by aplicado_en,id),'[]') into prev from public.hila_cancelaciones_prod where reserva_id=c.reserva_id and id<>c.id and estado='aplicado' and importe_mp_centavos>0 and referencia_reembolso is not null;
 return jsonb_build_object('ok',true,'ambiente','produccion','id',c.id,'estado',c.estado,'enviar',claimed,'orden_id',c.orden_id,'pago_id',c.pago_id,'referencia_externa',c.referencia_externa,'importe_centavos',coalesce(c.reembolso_base_mp_centavos,case when c.solicitud->>'solucion'='saldo' then 0 else c.importe_centavos end),
 'importe_comercial_centavos',c.importe_centavos,'precio_original_centavos',coalesce(c.precio_mp_centavos,c.precio_original_centavos),
 'precio_comercial_centavos',c.precio_original_centavos,'solucion',c.solicitud->>'solucion','fuentes_v2',c.precio_mp_centavos is not null,'pagado_cliente_centavos',c.pagado_cliente_centavos,'mensualidades',c.mensualidades,'previos',prev,'devuelto_previo_centavos',(select coalesce(sum(coalesce(t.reembolso_base_mp_centavos,t.importe_centavos)),0) from public.hila_cancelaciones_prod t where t.reserva_id=c.reserva_id and t.id<>c.id and t.estado='aplicado' and t.importe_mp_centavos>0),'correo_estado',c.correo_estado,'importe_mp_centavos',c.importe_mp_centavos);
end $fn$;

create or replace function public.hila_saldo_liquidar_fuentes_interno_prod(p_cancelacion_id uuid,p_codigo text)
returns jsonb language plpgsql volatile set search_path='' as $fn$
declare c public.hila_cancelaciones_prod%rowtype; r public.reservas%rowtype; a public.hila_saldo_aplicaciones_prod%rowtype;
 s public.hila_saldos_prod%rowtype; anterior public.hila_saldo_restituciones_prod%rowtype;
 nuevo public.hila_saldos_prod%rowtype; pago public.pagos%rowtype; q jsonb; previo bigint; credito_previo bigint; cash_previo bigint;
 n integer; casos integer; bruto integer; fee integer; cash integer; tokens text; nuevo_importe integer;
begin
 select * into c from public.hila_cancelaciones_prod where id=p_cancelacion_id;
 if not found then raise exception 'Cancelacion inexistente'; end if;
 select * into strict r from public.reservas where id=c.reserva_id for update;
 select * into strict c from public.hila_cancelaciones_prod where id=p_cancelacion_id for update;
 if c.estado<>'aplicado' or c.aplicado_en is null then raise exception 'Cancelacion no aplicada'; end if;
 select * into anterior from public.hila_saldo_restituciones_prod where cancelacion_id=c.id;
 if found then return jsonb_build_object('ok',true,'reintento',true,'saldo_nuevo_id',anterior.saldo_nuevo_id,
  'saldo_restituido_centavos',anterior.saldo_restituido_centavos,'saldo_vencido_centavos',anterior.saldo_vencido_centavos,
  'saldo_renovado_centavos',anterior.saldo_renovado_centavos); end if;
 -- Un caso ya reclamado debe terminar de conciliar aunque se cierre el canje.
 select ap.* into strict a from public.hila_saldo_aplicaciones_prod ap join public.hila_checkout_intentos i on i.id=ap.intento_id
 where i.reserva_id=r.id and i.estado='confirmado' and ap.estado='consumido';
 select * into strict s from public.hila_saldos_prod where id=a.saldo_id for update;
 select count(*) into casos from public.hila_cancelaciones_prod where reserva_id=r.id and estado='aplicado' and id<>c.id;
 select count(*),coalesce(sum(elegible_centavos),0),coalesce(sum(credito_original_centavos),0),coalesce(sum(efectivo_base_centavos),0)
 into n,previo,credito_previo,cash_previo from public.hila_saldo_restituciones_prod where intento_id=a.intento_id;
 if n<>casos or previo>r.total_centavos then raise exception 'Cancelaciones anteriores sin desglose'; end if;
 bruto:=(c.estimacion->>'base_centavos')::integer-(c.estimacion->>'ajuste_descuento_centavos')::integer;
 fee:=(c.estimacion->>'comision_centavos')::integer;
 q:=public.hila_saldo_dividir_devolucion_interno_prod(r.total_centavos,a.importe_centavos,previo::integer,bruto,fee,
 c.solicitud->>'solucion',c.solicitud->>'motivo',s.expira_en,c.aplicado_en);
 cash:=(q->>'reembolso_mp_base_centavos')::integer;
 nuevo_importe:=(q->>'saldo_nuevo_centavos')::integer;
 if c.precio_original_centavos<>r.total_centavos or c.importe_centavos is distinct from (q->>'total_comercial_centavos')::integer
 or fee is distinct from (q->>'comision_centavos')::integer
 or credito_previo+(q->>'credito_original_centavos')::integer>a.importe_centavos
 or cash_previo+(q->>'efectivo_base_centavos')::integer>r.total_centavos-a.importe_centavos
 then raise exception 'Montos por fuente no concilian'; end if;
 if a.importe_centavos=r.total_centavos then
  if exists(select 1 from public.pagos where reserva_id=r.id) then raise exception 'Pago externo inesperado'; end if;
 else
  select * into strict pago from public.pagos where reserva_id=r.id and estado in ('aprobado','reembolsado') and verificado_en is not null;
  if pago.monto_centavos<>r.total_centavos-a.importe_centavos or pago.orden_proveedor is distinct from c.orden_id or pago.referencia_proveedor is distinct from c.pago_id then
   raise exception 'Pago externo no concilia';
  end if;
 end if;
 if cash=0 then
  if c.importe_mp_centavos is distinct from 0 or c.referencia_reembolso is not null then raise exception 'Reembolso externo inesperado'; end if;
 else
  if c.referencia_reembolso is null or c.referencia_reembolso !~ '^REF[A-Z0-9]{1,80}$' or c.referencia_reembolso like 'REFTST%'
   or c.importe_mp_centavos is null or not(c.importe_mp_centavos=cash or
   (cash=pago.monto_centavos and cash_previo=0 and c.importe_mp_centavos=pago.pagado_cliente_centavos))
   then raise exception 'Reembolso externo no concilia'; end if;
 end if;
 if nuevo_importe>0 then
  if p_codigo is null or p_codigo !~ '^[a-f0-9]{64}$' then raise exception 'Codigo privado invalido'; end if;
  tokens:=p_codigo;
  insert into public.hila_saldos_prod(cancelacion_id,codigo_hash,importe_centavos,emitido_en,expira_en)
  values(c.id,sha256(convert_to(tokens,'UTF8')),nuevo_importe,c.aplicado_en,(q->>'vigencia_nueva')::timestamptz) returning * into nuevo;
 end if;
 insert into public.hila_saldo_restituciones_prod(cancelacion_id,intento_id,elegible_centavos,credito_original_centavos,efectivo_base_centavos,
  comision_centavos,reembolso_mp_base_centavos,saldo_restituido_centavos,saldo_vencido_centavos,saldo_renovado_centavos,saldo_desde_efectivo_centavos,
  saldo_nuevo_id,vigencia_original,aplicado_en)
 values(c.id,a.intento_id,bruto,(q->>'credito_original_centavos')::integer,(q->>'efectivo_base_centavos')::integer,
  fee,cash,(q->>'saldo_restituido_centavos')::integer,(q->>'saldo_vencido_centavos')::integer,(q->>'saldo_renovado_centavos')::integer,
  (q->>'saldo_desde_efectivo_centavos')::integer,nuevo.id,s.expira_en,c.aplicado_en);
 return q||jsonb_build_object('ok',true,'reintento',false,'saldo_nuevo_id',nuevo.id)
  ;
end $fn$;

create or replace function public.hila_cancelacion_aplicar_prod(p_id uuid,p_ref text,p_importe_mp integer)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare c public.hila_cancelaciones_prod%rowtype; r public.reservas%rowtype; n integer; devuelto bigint;
begin
 select * into c from public.hila_cancelaciones_prod where id=p_id;
 if not found then raise exception 'Caso inexistente'; end if;
 select * into strict r from public.reservas where id=c.reserva_id for update;
 select * into strict c from public.hila_cancelaciones_prod where id=p_id for update;
 if c.precio_mp_centavos is not null then raise exception 'Caso requiere liquidacion por fuentes'; end if;
 if c.importe_centavos=0 then
 if p_ref is not null or p_importe_mp is distinct from 0 then raise exception 'Cancelacion sin devolucion incompatible'; end if;
 else
 if p_ref is null or p_ref !~ '^REF[A-Z0-9]{1,80}$' or p_ref like 'REFTST%' or p_importe_mp is null or not(p_importe_mp=c.importe_centavos or (c.importe_centavos=c.precio_original_centavos and p_importe_mp=c.pagado_cliente_centavos))
 then raise exception 'Importe de proveedor incompatible'; end if;
 end if;
 if c.estado='aplicado' then
 if c.referencia_reembolso is distinct from p_ref or c.importe_mp_centavos is distinct from p_importe_mp then raise exception 'Conciliacion diferente'; end if;
 return jsonb_build_object('ok',true,'ambiente','produccion','estado','aplicado'); end if;
 if c.estado<>'solicitado' or r.estado<>'pagada' or r.total_centavos<>c.precio_original_centavos then raise exception 'Estado incompatible'; end if;
 perform 1 from public.salidas where id in (select salida_id from public.detalle_reserva where reserva_id=r.id) order by id for update;
 select coalesce(sum(importe_centavos),0) into devuelto from public.hila_cancelaciones_prod where reserva_id=r.id and estado='aplicado';
 if devuelto is distinct from (c.estimacion->>'devuelto_previo_centavos')::bigint or devuelto+c.importe_centavos>r.total_centavos then raise exception 'Saldo incompatible'; end if;
 update public.hila_lugares l set estado='cancelado',cancelado_en=clock_timestamp() where l.reserva_id=r.id and l.estado='activo'
 and exists(select 1 from jsonb_array_elements(c.estimacion->'lineas') x where l.salida_id=(x->>'salida_id')::uuid and l.numero=(x->>'participante')::integer);
 get diagnostics n=row_count;
 if n<>(c.estimacion->>'lugares_afectados')::integer or n<=0 then raise exception 'Inventario no concilia'; end if;
 if not exists(select 1 from public.hila_lugares where reserva_id=r.id and estado='activo') then
 if devuelto+c.importe_centavos=r.total_centavos then
 update public.pagos set estado='reembolsado' where reserva_id=r.id and referencia_proveedor=c.pago_id and estado='aprobado';
 if not found then raise exception 'Pago incompatible'; end if;
 update public.reservas set estado='reembolsada' where id=r.id;
 else update public.reservas set estado='cancelada' where id=r.id; end if;
 end if;
 -- Cancel pending obsolete mail; accepted mail remains as audit history.
 update public.hila_correos_prod q set estado='cancelado',finalizado_en=clock_timestamp() where q.reserva_id=r.id and q.estado='pendiente'
 and (q.tipo='grupo_listo' or not exists(select 1 from public.hila_lugares where reserva_id=r.id and estado='activo')
 or (q.tipo='registro_individual' and not exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=q.numero and l.estado='activo')));
 update public.hila_cancelaciones_prod set estado='aplicado',aplicado_en=clock_timestamp(),referencia_reembolso=p_ref,importe_mp_centavos=p_importe_mp where id=c.id;
 return jsonb_build_object('ok',true,'ambiente','produccion','estado','aplicado','lugares_liberados',n);
end $fn$;

create or replace function public.hila_cancelacion_aplicar_fuentes_prod(p_id uuid,p_ref text,p_importe_mp integer,p_codigo text)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare c public.hila_cancelaciones_prod%rowtype; r public.reservas%rowtype; n integer; devuelto bigint; efectivo_devuelto bigint; a public.hila_saldo_aplicaciones_prod%rowtype; f jsonb; ahora timestamptz;
begin
 select * into c from public.hila_cancelaciones_prod where id=p_id;
 if not found then raise exception 'Caso inexistente'; end if;
 select * into strict r from public.reservas where id=c.reserva_id for update;
 select * into strict c from public.hila_cancelaciones_prod where id=p_id for update;
 if c.precio_mp_centavos is null then return public.hila_cancelacion_aplicar_prod(p_id,p_ref,p_importe_mp); end if;
 if c.reembolso_base_mp_centavos=0 then
 if p_ref is not null or p_importe_mp is distinct from 0 then raise exception 'Devolucion externa inesperada'; end if;
 else
 if p_ref is null or p_ref !~ '^REF[A-Z0-9]{1,80}$' or p_ref like 'REFTST%' or p_importe_mp is null or not(p_importe_mp=c.reembolso_base_mp_centavos or (c.reembolso_base_mp_centavos=c.precio_mp_centavos and p_importe_mp=c.pagado_cliente_centavos))
 then raise exception 'Importe externo incompatible'; end if;
 end if;
 if c.estado='aplicado' then
 if c.referencia_reembolso is distinct from p_ref or c.importe_mp_centavos is distinct from p_importe_mp then raise exception 'Conciliacion diferente'; end if;
 return jsonb_build_object('ok',true,'ambiente','produccion','estado','aplicado'); end if;
 if c.estado<>'solicitado' or r.estado<>'pagada' or r.total_centavos<>c.precio_original_centavos then raise exception 'Estado incompatible'; end if;
 perform 1 from public.salidas where id in (select salida_id from public.detalle_reserva where reserva_id=r.id) order by id for update;
 select coalesce(sum(importe_centavos),0) into devuelto from public.hila_cancelaciones_prod where reserva_id=r.id and estado='aplicado';
 if devuelto is distinct from (c.estimacion->>'devuelto_previo_centavos')::bigint or devuelto+c.importe_centavos>r.total_centavos then raise exception 'Saldo incompatible'; end if;
 update public.hila_lugares l set estado='cancelado',cancelado_en=clock_timestamp() where l.reserva_id=r.id and l.estado='activo'
 and exists(select 1 from jsonb_array_elements(c.estimacion->'lineas') x where l.salida_id=(x->>'salida_id')::uuid and l.numero=(x->>'participante')::integer);
 get diagnostics n=row_count;
 if n<>(c.estimacion->>'lugares_afectados')::integer or n<=0 then raise exception 'Inventario no concilia'; end if;
 select coalesce(sum(coalesce(reembolso_base_mp_centavos,importe_centavos)),0) into efectivo_devuelto from public.hila_cancelaciones_prod where reserva_id=r.id and estado='aplicado' and importe_mp_centavos>0;
 if efectivo_devuelto+c.reembolso_base_mp_centavos>c.precio_mp_centavos then raise exception 'Reembolso supera cobro externo'; end if;
 if not exists(select 1 from public.hila_lugares where reserva_id=r.id and estado='activo') then
 if c.precio_mp_centavos>0 and efectivo_devuelto+c.reembolso_base_mp_centavos=c.precio_mp_centavos then
 update public.pagos set estado='reembolsado' where reserva_id=r.id and referencia_proveedor=c.pago_id and estado='aprobado';
 if not found then raise exception 'Pago incompatible'; end if;
 end if;
 update public.reservas set estado=case when c.precio_mp_centavos=r.total_centavos and efectivo_devuelto+c.reembolso_base_mp_centavos=r.total_centavos then 'reembolsada' else 'cancelada' end where id=r.id;
 end if;
 -- Cancel pending obsolete mail; accepted mail remains as audit history.
 update public.hila_correos_prod q set estado='cancelado',finalizado_en=clock_timestamp() where q.reserva_id=r.id and q.estado='pendiente'
 and (q.tipo='grupo_listo' or not exists(select 1 from public.hila_lugares where reserva_id=r.id and estado='activo')
 or (q.tipo='registro_individual' and not exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=q.numero and l.estado='activo')));
 ahora:=clock_timestamp();
 update public.hila_cancelaciones_prod set estado='aplicado',aplicado_en=ahora,referencia_reembolso=p_ref,importe_mp_centavos=p_importe_mp where id=c.id;
 select ap.* into a from public.hila_saldo_aplicaciones_prod ap join public.hila_checkout_intentos i on i.id=ap.intento_id where i.reserva_id=r.id and ap.estado='consumido';
 if found then
  f:=public.hila_saldo_liquidar_fuentes_interno_prod(c.id,p_codigo);
 elsif c.solicitud->>'solucion'='saldo' then
  if c.importe_centavos<=0 or p_codigo is null or p_codigo !~ '^[a-f0-9]{64}$' then raise exception 'Emision no autorizada'; end if;
  insert into public.hila_saldos_prod(cancelacion_id,codigo_hash,importe_centavos,emitido_en,expira_en)
  values(c.id,sha256(convert_to(p_codigo,'UTF8')),c.importe_centavos,ahora,((ahora at time zone 'America/Mexico_City')+interval '6 months') at time zone 'America/Mexico_City');
 end if;
 return jsonb_build_object('ok',true,'ambiente','produccion','estado','aplicado','lugares_liberados',n);
end $fn$;

create or replace function public.hila_cancelacion_correo_prod(p_id uuid,p_accion text,p_proveedor text)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare c public.hila_cancelaciones_prod%rowtype; destinatario text; s public.hila_saldos_prod%rowtype; t public.hila_saldo_restituciones_prod%rowtype;
begin
 select * into c from public.hila_cancelaciones_prod where id=p_id and estado='aplicado' for update;
 if not found then return jsonb_build_object('ok',false); end if;
 select * into s from public.hila_saldos_prod where cancelacion_id=c.id;
 select * into t from public.hila_saldo_restituciones_prod where cancelacion_id=c.id;
 if p_accion='reclamar' and (c.correo_estado='pendiente' or
 (s.id is not null and c.correo_estado in ('revision','enviando') and c.correo_ultimo_intento<clock_timestamp()-interval '5 minutes')) and exists(select 1 from public.hila_configuracion where id and correos_habilitados) then
 select correo_comprador into destinatario from public.reservas where id=c.reserva_id;
 if destinatario is null or destinatario !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then update public.hila_cancelaciones_prod set correo_estado='revision' where id=c.id; return jsonb_build_object('ok',true,'ambiente','produccion','correo_estado','revision'); end if;
 update public.hila_cancelaciones_prod set correo_estado='enviando',correo_ultimo_intento=clock_timestamp() where id=c.id;
 return jsonb_build_object('ok',true,'ambiente','produccion','correo_estado','enviando','enviar',true,'destinatario',destinatario,'importe_centavos',c.importe_centavos,'importe_mp_centavos',c.importe_mp_centavos,'orden_id',c.orden_id,'lugares',(c.estimacion->>'lugares_afectados')::integer,
 'saldo_nuevo_centavos',coalesce(s.importe_centavos,0),'saldo_expira_en',s.expira_en,'saldo_codigo_hash',encode(s.codigo_hash,'hex'),
 'saldo_restituido_centavos',coalesce(t.saldo_restituido_centavos,0),'saldo_vencido_centavos',coalesce(t.saldo_vencido_centavos,0),
 'saldo_vigencia_original',t.vigencia_original);
 elsif p_accion='finalizar' and c.correo_estado='enviando' then
 update public.hila_cancelaciones_prod set correo_estado=case when p_proveedor ~ '^[A-Za-z0-9_-]{1,100}$' then 'aceptado' else 'revision' end,correo_proveedor=case when p_proveedor ~ '^[A-Za-z0-9_-]{1,100}$' then p_proveedor else null end where id=c.id returning * into c;
 end if;
 return jsonb_build_object('ok',true,'ambiente','produccion','correo_estado',c.correo_estado);
end $fn$;

create or replace function public.hila_cancelaciones_historial_prod(p_reserva_id uuid)
returns jsonb language sql stable set search_path='' as $fn$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'estado',case c.estado when 'descartado' then 'descartada' when 'aplicado' then 'resuelta' else 'pendiente_revision' end,
 'estado_caso',c.estado,'creado_en',c.creado_en,'solicitud',c.solicitud,'estimacion',c.estimacion - 'restantes',
 'reembolso',jsonb_build_object('estado',case when c.estado='aplicado' then 'confirmado' else c.estado end,'tipo',case when c.importe_centavos=c.precio_original_centavos then 'total' else 'parcial' end,
 'importe_centavos',c.importe_centavos,'precio_reserva_centavos',c.precio_original_centavos,'pagado_mp_centavos',c.pagado_cliente_centavos,'mensualidades_mp',c.mensualidades,'reembolso_mp_centavos',c.importe_mp_centavos,
 'saldo_nuevo_centavos',coalesce((select s.importe_centavos from public.hila_saldos_prod s where s.cancelacion_id=c.id),0),
 'saldo_restituido_centavos',coalesce((select t.saldo_restituido_centavos from public.hila_saldo_restituciones_prod t where t.cancelacion_id=c.id),0),
 'saldo_vencido_centavos',coalesce((select t.saldo_vencido_centavos from public.hila_saldo_restituciones_prod t where t.cancelacion_id=c.id),0),'aplicado_en',c.aplicado_en,'lugares_liberados',case when c.estado='aplicado' then (c.estimacion->>'lugares_afectados')::integer else null end,'correo_estado',c.correo_estado)) order by c.creado_en desc,c.id),'[]') from public.hila_cancelaciones_prod c where c.reserva_id=p_reserva_id;
$fn$;

create or replace function public.hila_manager_cancelacion_contexto_prod(p_reserva_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare r public.reservas%rowtype; q jsonb; pago public.pagos%rowtype; v bigint; i public.hila_checkout_intentos%rowtype; saldo integer; cash_back bigint;
begin
 perform public.hila_cancelacion_autorizar_prod();
 q:=public.hila_manager_asistencia_prod(p_reserva_id);
 if q->>'ok' is distinct from 'true' then return q; end if;
 select * into strict r from public.reservas where id=p_reserva_id;
 select * into strict i from public.hila_checkout_intentos where reserva_id=r.id and estado='confirmado';
 select * into pago from public.pagos where reserva_id=r.id;
 select coalesce((select a.importe_centavos from public.hila_saldo_aplicaciones_prod a where a.intento_id=i.id and a.estado='consumido'),0) into saldo;
 select coalesce(sum(importe_mp_centavos),0) into cash_back from public.hila_cancelaciones_prod where reserva_id=r.id and estado='aplicado';
 select coalesce(sum(importe_centavos),0) into v from public.hila_cancelaciones_prod where reserva_id=r.id and estado='aplicado';
 return q||jsonb_build_object('total_centavos',r.total_centavos,'orden_id',i.orden_id,'pagado_cliente_centavos',coalesce(pago.pagado_cliente_centavos,0),'precio_mp_centavos',r.total_centavos-saldo,'saldo_usado_centavos',saldo,'dinero_devuelto_centavos',cash_back,'saldos_habilitados',(select saldos_habilitados from public.hila_configuracion where id),'mensualidades',pago.mensualidades,'fecha_pago',(r.pagada_en at time zone 'America/Mexico_City')::date,'hoy',(now() at time zone 'America/Mexico_City')::date,'devuelto_centavos',v,'saldo_hila_centavos',r.total_centavos-v,'casos',public.hila_cancelaciones_historial_prod(r.id),'comision_automatica',(select jsonb_build_object('importe_centavos',importe_centavos,'evidencia','Reporte MP · operacion '||operacion) from public.hila_comisiones_reporte_prod where reserva_id=r.id and estado='verificado'),'comision_registrada',(select jsonb_build_object('importe_centavos',importe_centavos,'evidencia',evidencia) from public.hila_comisiones_cancelacion_prod where reserva_id=r.id));
end $fn$;
create or replace function public.hila_manager_panel()
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare filas jsonb; metricas jsonb; u uuid;
begin
 u:=public.hila_manager_autorizar();
 if exists(select 1 from public.reservas r where r.estado='pagada' and not public.hila_reserva_liquidada_interno_prod(r.id)) then raise exception 'Hay compras pendientes de conciliacion administrativa'; end if;
 with recientes as (
  select r.*,i.orden_id from public.reservas r join public.hila_checkout_intentos i on i.reserva_id=r.id
  where r.estado in ('pagada','reembolsada','cancelada') and i.estado='confirmado' order by r.pagada_en desc,r.id limit 100
 )
 select coalesce(jsonb_agg(jsonb_build_object(
 'id',r.id,'orden_id',r.orden_id,'nombre_organizador',r.nombre_comprador,'cantidad',r.cantidad,'total_centavos',r.total_centavos,
 'pagada_en',r.pagada_en,'estado',r.estado,
 'saldo_aplicado_centavos',coalesce((select a.importe_centavos from public.hila_saldo_aplicaciones_prod a join public.hila_checkout_intentos j on j.id=a.intento_id where j.reserva_id=r.id and a.estado='consumido'),0),
 'cobro_mp_centavos',coalesce((select p.monto_centavos from public.pagos p where p.reserva_id=r.id and p.orden_proveedor=r.orden_id and p.verificado_en is not null),0),
 'saldo_emitido_centavos',coalesce((select sum(s.importe_centavos) from public.hila_saldos_prod s join public.hila_cancelaciones_prod c on c.id=s.cancelacion_id where c.reserva_id=r.id and c.estado='aplicado'),0),
 'dinero_devuelto_centavos',coalesce((select sum(c.importe_mp_centavos) from public.hila_cancelaciones_prod c where c.reserva_id=r.id and c.estado='aplicado' ),0),'cantidad_activa',(select count(*) from public.participantes p where p.reserva_id=r.id and exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo')),
 'reembolso_parcial_centavos',(select coalesce(sum(c.importe_centavos),0) from public.hila_cancelaciones_prod c where c.reserva_id=r.id and c.estado='aplicado'), 'casos_pendientes',(select count(*) from public.hila_cancelaciones_prod c where c.reserva_id=r.id and c.estado in ('preparado','solicitado')),
 'experiencias',(select coalesce(jsonb_agg(jsonb_build_object('salida_id',s.id,'nombre',e.nombre,'fecha',s.fecha_salida,
 'lugares_activos',(select count(*) from public.hila_lugares l where l.reserva_id=r.id and l.salida_id=s.id and l.estado='activo'),'lugares_originales',d.cantidad) order by s.fecha_salida,e.nombre),'[]'::jsonb)
 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id where d.reserva_id=r.id),
 'participantes',(select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'numero',p.numero,'estado',case when not exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo') then 'cancelado' else p.estado end,
 'nombre_completo',case when p.estado='completado' then nullif(btrim(concat_ws(' ',p.nombre,p.apellido)),'') else null end,
 'ficha_disponible',public.hila_manager_ficha_disponible_prod(p.id,u),
 'salidas_canceladas',array(select l.salida_id from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='cancelado' order by l.salida_id)) order by p.numero),'[]'::jsonb)
 from public.participantes p where p.reserva_id=r.id),'correos_enviados',0
 ) order by r.pagada_en desc,r.id),'[]'::jsonb) into filas from recientes r;
 select jsonb_build_object('reservas',count(*) filter(where r.estado='pagada'),'total_centavos',coalesce(sum(r.total_centavos-(select coalesce(sum(c.importe_centavos),0) from public.hila_cancelaciones_prod c where c.reserva_id=r.id and c.estado='aplicado')),0),
 'lugares',coalesce(sum((select count(*) from public.participantes p where p.reserva_id=r.id and exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo'))),0),
 'completados',coalesce(sum((select count(*) from public.participantes p where p.reserva_id=r.id and p.estado='completado' and exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo'))),0),
 'apartados_pendientes',(select count(*) from public.reservas a where a.estado='pendiente'),
 'cobros_mp_centavos',(select coalesce(sum(p.monto_centavos),0) from public.pagos p where p.estado in ('aprobado','reembolsado') and p.verificado_en is not null),
 'devuelto_mp_centavos',(select coalesce(sum(c.importe_mp_centavos),0) from public.hila_cancelaciones_prod c where c.estado='aplicado'),
 'saldo_emitido_centavos',(select coalesce(sum(s.importe_centavos),0) from public.hila_saldos_prod s),
 'saldo_disponible_centavos',(select coalesce(sum(public.hila_saldo_importe_disponible_interno_prod(s.id)),0) from public.hila_saldos_prod s)) into metricas
 from public.reservas r where r.estado in ('pagada','cancelada','reembolsada') and exists(select 1 from public.hila_checkout_intentos i where i.reserva_id=r.id and i.estado='confirmado');
 return jsonb_build_object('ok',true,'ambiente','produccion','reservas',filas,'metricas',metricas,'cancelaciones_habilitadas',((select reembolsos_habilitados and politica_cancelacion_prod='comision_real' from public.hila_configuracion where id) and exists(select 1 from public.hila_manager_usuarios where usuario_id=u and activo and reembolsos_autorizados)));
end $fn$;

revoke all on function public.hila_saldo_liquidar_fuentes_interno_prod(uuid,text),public.hila_cancelacion_aplicar_fuentes_prod(uuid,text,integer,text) from public,anon,authenticated,service_role;
grant execute on function public.hila_cancelacion_aplicar_fuentes_prod(uuid,text,integer,text) to service_role;
-- Checkout wrappers granted only to the backend; both feature flags remain false.
grant execute on function public.hila_saldo_cotizar_prod(uuid[],integer,text,text),public.hila_saldo_preparar_checkout_prod(uuid,uuid[],integer,text,text,integer,text,integer),
 public.hila_saldo_confirmar_total_prod(uuid),public.hila_saldo_asociar_orden_prod(uuid,text,text,integer),
 public.hila_saldo_confirmar_pago_prod(uuid,text,text,text,integer,bigint,integer,boolean),public.hila_saldo_liberar_checkout_prod(uuid,text,text,integer,text) to service_role;

do $regresion$
declare fecha date; v uuid; w uuid; i uuid; j uuid; k uuid; l uuid; m uuid; rid uuid; rid2 uuid; rid3 uuid; cid uuid:=gen_random_uuid(); cid2 uuid:=gen_random_uuid(); cid3 uuid:=gen_random_uuid(); cid4 uuid:=gen_random_uuid(); sid uuid; u uuid; x jsonb; q jsonb; tok text; ref text; o text; pay text; marca text; hoy date:=(now() at time zone 'America/Mexico_City')::date;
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

  q:=public.hila_manager_cancelacion_prod(rid,array[v],array[1],'cliente',hoy,null,null,null,null,null,'saldo');
  if q->>'total_estimado_centavos' is distinct from '580000' or q->>'reembolso_mp_base_centavos' is distinct from '0' then raise exception 'Cotizacion de emision'; end if;
  x:=public.hila_manager_cancelacion_prod(rid,array[v],array[1],'cliente',hoy,cid,580000,hoy,null,null,'saldo');
  if x->>'estado' is distinct from 'preparado' then raise exception 'Preparacion de emision'; end if;
  x:=public.hila_manager_cancelacion_caso_prod(cid,'iniciar');
  x:=public.hila_cancelacion_datos_prod(cid,true);
  if x->>'enviar' is distinct from 'true' or x->>'importe_centavos' is distinct from '0' then raise exception 'Emision enviaria dinero'; end if;
  tok:=repeat('a',64);
  x:=public.hila_cancelacion_aplicar_fuentes_prod(cid,null,0,tok);
  if x->>'estado' is distinct from 'aplicado' then raise exception 'Emision no aplicada'; end if;
  select id into strict sid from public.hila_saldos_prod where cancelacion_id=cid;
  if public.hila_saldo_importe_disponible_interno_prod(sid)<>580000 or public.hila_ocupacion(v)<>0 then raise exception 'Emision o cupo incorrecto'; end if;
  x:=public.hila_cancelacion_aplicar_fuentes_prod(cid,null,0,tok);
  if (select count(*) from public.hila_saldos_prod where cancelacion_id=cid)<>1 then raise exception 'Doble emision'; end if;
  x:=public.hila_cancelacion_correo_prod(cid,'reclamar',null);
  if x->>'saldo_codigo_hash' is distinct from encode(sha256(convert_to(tok,'UTF8')),'hex') or x->>'saldo_nuevo_centavos' is distinct from '580000' or x ? 'codigo' then raise exception 'Notificacion de saldo'; end if;
  -- Compra 4000 con saldo; cancelar por cliente y recuperar el mismo crédito.
  x:=public.hila_saldo_preparar_checkout_interno_prod(j,array[w],1,'Regresion saldo','saldo@example.invalid',400000,tok,400000);
  if x->>'ok' is distinct from 'true' then raise exception 'Checkout saldo total'; end if;
  rid2:=(x->>'reserva_id')::uuid;
  x:=public.hila_saldo_confirmar_total_interno_prod(j);
  q:=public.hila_manager_cancelacion_prod(rid2,array[w],array[1],'cliente',hoy,null,null,null,null,null,'reembolso');
  if q->>'saldo_restituido_centavos' is distinct from '400000' or q->>'reembolso_mp_base_centavos' is distinct from '0' then raise exception 'Cotizacion de restitucion'; end if;
  x:=public.hila_manager_cancelacion_prod(rid2,array[w],array[1],'cliente',hoy,cid2,400000,hoy,null,null,'reembolso');
  if x->>'estado' is distinct from 'preparado' then raise exception 'Caso saldo total'; end if;
  x:=public.hila_manager_cancelacion_caso_prod(cid2,'iniciar');x:=public.hila_cancelacion_datos_prod(cid2,true);
  if x->>'precio_original_centavos' is distinct from '0' or x->>'enviar' is distinct from 'true' then raise exception 'Saldo pura fuente'; end if;
  x:=public.hila_cancelacion_aplicar_fuentes_prod(cid2,null,0,repeat('b',64));
  if public.hila_saldo_importe_disponible_interno_prod(sid)<>580000 or exists(select 1 from public.pagos where reserva_id=rid2) or exists(select 1 from public.hila_saldos_prod where cancelacion_id=cid2) then raise exception 'Restitucion original'; end if;
  -- Dos plazas por 11600: saldo 5800, pago externo 5800. Cancelar una
  -- plaza y conciliar sólo su parte proporcional (2900 dinero/2900 saldo).
  x:=public.hila_saldo_preparar_checkout_interno_prod(k,array[v],2,'Regresion saldo','saldo@example.invalid',1160000,tok,580000);
  if x->>'ok' is distinct from 'true' then raise exception 'Checkout mixto'; end if;
  rid3:=(x->>'reserva_id')::uuid;ref:=x->>'referencia_externa';o:='ORDREG'||upper(replace(k::text,'-',''));pay:='PAYREG'||upper(replace(k::text,'-',''));
  x:=public.hila_saldo_asociar_orden_interno_prod(k,o,ref,580000);
  x:=public.hila_saldo_confirmar_pago_interno_prod(k,o,pay,ref,580000,620000,24,true);
  if x->>'ok' is distinct from 'true' then raise exception 'Conciliacion mixta'; end if;
  q:=public.hila_manager_cancelacion_prod(rid3,array[v],array[1],'cliente',hoy,null,null,null,10000,'Regresion comision','reembolso');
  if q->>'saldo_restituido_centavos' is distinct from '290000' or q->>'reembolso_mp_base_centavos' is distinct from '285000' then raise exception 'Reparto mixto'; end if;
  x:=public.hila_manager_cancelacion_prod(rid3,array[v],array[1],'cliente',hoy,cid3,575000,hoy,10000,'Regresion comision','reembolso');
  if x->>'estado' is distinct from 'preparado' then raise exception 'Caso mixto'; end if;
  x:=public.hila_manager_cancelacion_caso_prod(cid3,'iniciar');x:=public.hila_cancelacion_datos_prod(cid3,true);
  if x->>'importe_centavos' is distinct from '285000' or x->>'precio_original_centavos' is distinct from '580000' then raise exception 'Importe externo incorrecto'; end if;
  x:=public.hila_cancelacion_aplicar_fuentes_prod(cid3,'REFREG'||upper(replace(cid3::text,'-','')),285000,repeat('c',64));
  if public.hila_saldo_importe_disponible_interno_prod(sid)<>290000 or public.hila_ocupacion(v)<>1 then raise exception 'Parcial mixto'; end if;
  -- Simular vencimiento de crédito: segunda cancelación por HILA genera nuevo
  -- crédito sólo por la parte usada, no por todo el importe comercial.
  update public.hila_saldos_prod set emitido_en=now()-interval '7 months',expira_en=(((now()-interval '7 months') at time zone 'America/Mexico_City')+interval '6 months') at time zone 'America/Mexico_City' where id=sid;
  q:=public.hila_manager_cancelacion_prod(rid3,array[v],array[2],'hila',hoy,null,null,null,null,null,'reembolso');
  if q->>'saldo_renovado_centavos' is distinct from '290000' or q->>'reembolso_mp_base_centavos' is distinct from '290000' then raise exception 'Renovacion HILA'; end if;
  x:=public.hila_manager_cancelacion_prod(rid3,array[v],array[2],'hila',hoy,cid4,580000,hoy,null,null,'reembolso');
  x:=public.hila_manager_cancelacion_caso_prod(cid4,'iniciar');x:=public.hila_cancelacion_datos_prod(cid4,true);
  if x->>'devuelto_previo_centavos' is distinct from '285000' then raise exception 'Historial externo'; end if;
  x:=public.hila_cancelacion_aplicar_fuentes_prod(cid4,'REFREG'||upper(replace(cid4::text,'-','')),290000,repeat('d',64));
  if not exists(select 1 from public.hila_saldos_prod where cancelacion_id=cid4 and importe_centavos=290000) or public.hila_ocupacion(v)<>0 then raise exception 'Renovacion no aplicada'; end if;
  raise exception using errcode='PZ020',message='ROLLBACK_REGRESION_020';
 exception when sqlstate 'PZ020' then
  get stacked diagnostics marca=message_text;
  if marca<>'ROLLBACK_REGRESION_020' then raise; end if;
 end;
 if exists(select 1 from public.hila_configuracion where ventas_habilitadas or saldos_habilitados)
 or exists(select 1 from public.hila_saldos_prod) or exists(select 1 from public.hila_saldo_restituciones_prod)
 or exists(select 1 from public.reservas where id in(rid,rid2,rid3)) or exists(select 1 from public.salidas where id in(v,w)) then raise exception 'Regresion no revertida'; end if;
end $regresion$;

do $permisos$
begin
 if has_function_privilege('anon','public.hila_cancelacion_aplicar_fuentes_prod(uuid,text,integer,text)','EXECUTE')
 or has_function_privilege('authenticated','public.hila_cancelacion_aplicar_fuentes_prod(uuid,text,integer,text)','EXECUTE')
 or has_function_privilege('service_role','public.hila_saldo_liquidar_fuentes_interno_prod(uuid,text)','EXECUTE')
 or not has_function_privilege('service_role','public.hila_cancelacion_aplicar_fuentes_prod(uuid,text,integer,text)','EXECUTE')
 then raise exception 'Permisos de saldo incorrectos'; end if;
end $permisos$;
commit;
select 'HILA PROD: cancelaciones y emision de saldo verificadas (sin activar)' as resultado,
 (select ventas_habilitadas from public.hila_configuracion where id) as ventas_habilitadas,
 (select saldos_habilitados from public.hila_configuracion where id) as saldos_habilitados,
 (select count(*) from public.hila_saldos_prod) as saldos_emitidos;
