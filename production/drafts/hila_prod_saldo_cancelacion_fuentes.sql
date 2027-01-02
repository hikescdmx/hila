-- BORRADOR: NO EJECUTAR. Requiere la integración de casos y Edge en una
-- sola entrega. Ningún permiso externo ni movimiento de dinero.
begin;
do $preflight$
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and not ventas_habilitadas and not saldos_habilitados)
 or to_regprocedure('public.hila_reserva_liquidada_interno_prod(uuid)') is null then
  raise exception 'Requiere checkout privado de saldo y ventas/saldo cerrados';
 end if;
end $preflight$;

-- Distribución acumulativa del valor elegible, antes de comisión, en centavos.
-- El descuento comercial ya fue calculado por hila_cancelacion_paso_prod.
-- Acumular antes de redondear evita perder o duplicar centavos entre cancelaciones.
create function public.hila_saldo_dividir_devolucion_interno_prod(
 p_total integer,p_saldo integer,p_elegible_previo integer,p_elegible integer,
 p_comision integer,p_solucion text,p_motivo text,p_vencimiento timestamptz,p_aplicado_en timestamptz
) returns jsonb language plpgsql immutable set search_path='' as $fn$
declare credito integer; efectivo integer; comision integer; convertir integer:=0;
 restituido integer:=0; vencido integer:=0; renovado integer:=0;
begin
 if p_total is null or p_total<=0 or p_saldo is null or p_saldo not between 1 and p_total
 or p_elegible_previo is null or p_elegible_previo<0 or p_elegible is null or p_elegible<0
 or p_elegible_previo::bigint+p_elegible>p_total
 or p_comision is null or p_comision<0
 or p_solucion is null or p_solucion not in ('reembolso','saldo')
 or p_motivo is null or p_motivo not in ('cliente','hila','clima','cambio_hila')
 or (p_solucion='saldo' and p_motivo<>'cliente')
 or (p_comision<>0 and (p_solucion='saldo' or p_motivo<>'cliente'))
 or p_vencimiento is null or p_aplicado_en is null then
  raise exception 'Distribucion de fuentes invalida';
 end if;
 credito:=round((p_elegible_previo::numeric+p_elegible)*p_saldo/p_total)::integer
        -round(p_elegible_previo::numeric*p_saldo/p_total)::integer;
 efectivo:=p_elegible-credito;
 comision:=least(p_comision,efectivo);
 if p_solucion='saldo' then convertir:=efectivo; end if;
 if credito>0 then
  if p_vencimiento>p_aplicado_en then restituido:=credito;
  elsif p_motivo='cliente' then vencido:=credito;
  else renovado:=credito;
  end if;
 end if;
 return jsonb_build_object('elegible_centavos',p_elegible,'credito_original_centavos',credito,
  'efectivo_base_centavos',efectivo,'comision_centavos',comision,
  'reembolso_mp_base_centavos',efectivo-comision-convertir,
  'saldo_restituido_centavos',restituido,'saldo_vencido_centavos',vencido,
  'saldo_renovado_centavos',renovado,'saldo_desde_efectivo_centavos',convertir,
  'saldo_nuevo_centavos',renovado+convertir,'total_comercial_centavos',p_elegible-comision,
  'vigencia_original',p_vencimiento,
  'vigencia_nueva',case when renovado+convertir>0 then ((p_aplicado_en at time zone 'America/Mexico_City')+interval '6 months') at time zone 'America/Mexico_City' end);
end $fn$;

-- Una fila por cancelación aplicada. No cambiar las aplicaciones consumidas:
-- el libro conserva cada compra, cada restitución y cada nueva emisión.
create table public.hila_saldo_restituciones_prod(
 cancelacion_id uuid primary key references public.hila_cancelaciones_prod(id),
 intento_id uuid not null references public.hila_saldo_aplicaciones_prod(intento_id),
 elegible_centavos integer not null check(elegible_centavos>=0),
 credito_original_centavos integer not null check(credito_original_centavos>=0),
 efectivo_base_centavos integer not null check(efectivo_base_centavos>=0),
 comision_centavos integer not null check(comision_centavos>=0),
 reembolso_mp_base_centavos integer not null check(reembolso_mp_base_centavos>=0),
 saldo_restituido_centavos integer not null check(saldo_restituido_centavos>=0),
 saldo_vencido_centavos integer not null check(saldo_vencido_centavos>=0),
 saldo_renovado_centavos integer not null check(saldo_renovado_centavos>=0),
 saldo_desde_efectivo_centavos integer not null check(saldo_desde_efectivo_centavos>=0),
 saldo_nuevo_id uuid unique references public.hila_saldos_prod(id),
 vigencia_original timestamptz not null,
 aplicado_en timestamptz not null,
 check(elegible_centavos::bigint=credito_original_centavos::bigint+efectivo_base_centavos),
 check(credito_original_centavos::bigint=saldo_restituido_centavos::bigint+saldo_vencido_centavos+saldo_renovado_centavos),
 check(efectivo_base_centavos::bigint=comision_centavos::bigint+reembolso_mp_base_centavos+saldo_desde_efectivo_centavos),
 check((saldo_nuevo_id is not null)=(saldo_renovado_centavos::bigint+saldo_desde_efectivo_centavos>0))
);
create index hila_saldo_restituciones_intento on public.hila_saldo_restituciones_prod(intento_id);
alter table public.hila_saldo_restituciones_prod enable row level security;
revoke all on table public.hila_saldo_restituciones_prod from public,anon,authenticated,service_role;

-- Restituir al crédito original no cambia su fecha ni genera otro código.
-- Un crédito original vencido sigue sin ser utilizable; la renovación HILA
-- se emitirá como otro crédito con seis meses, exclusivamente por su importe.
create or replace function public.hila_saldo_importe_disponible_interno_prod(p_saldo_id uuid)
returns bigint language sql stable set search_path='' as $fn$
 select case when s.expira_en>statement_timestamp() then
 s.importe_centavos
 -coalesce((select sum(a.importe_centavos) from public.hila_saldo_aplicaciones_prod a
  where a.saldo_id=s.id and a.estado in ('retenido','consumido')),0)
 +coalesce((select sum(t.saldo_restituido_centavos) from public.hila_saldo_restituciones_prod t
  join public.hila_saldo_aplicaciones_prod a on a.intento_id=t.intento_id where a.saldo_id=s.id and a.estado='consumido'),0)
 else 0 end from public.hila_saldos_prod s where s.id=p_saldo_id;
$fn$;

-- Cotización de fuentes para una reserva pagada con saldo. Sólo el orquestador
-- puede usarla después de validar autorización, política, inventario y comisión.
-- p_elegible = base - ajuste de descuento, sin comisión.
-- No se usa para pagos históricos sin aplicación de saldo.
create function public.hila_saldo_cotizar_fuentes_interno_prod(
 p_reserva_id uuid,p_elegible integer,p_comision integer,p_solucion text,p_motivo text,p_aplicado_en timestamptz
) returns jsonb language plpgsql stable set search_path='' as $fn$
declare r public.reservas%rowtype; a public.hila_saldo_aplicaciones_prod%rowtype; s public.hila_saldos_prod%rowtype;
 previo bigint; casos integer; registrados integer;
begin
 select * into r from public.reservas where id=p_reserva_id and estado='pagada';
 if not found or not public.hila_reserva_liquidada_interno_prod(r.id) then raise exception 'Reserva no liquidada'; end if;
 select ap.* into strict a from public.hila_saldo_aplicaciones_prod ap join public.hila_checkout_intentos i on i.id=ap.intento_id
 where i.reserva_id=r.id and ap.estado='consumido' and i.estado='confirmado';
 select * into strict s from public.hila_saldos_prod where id=a.saldo_id;
 select count(*) into casos from public.hila_cancelaciones_prod where reserva_id=r.id and estado='aplicado';
 select count(*),coalesce(sum(elegible_centavos),0) into registrados,previo from public.hila_saldo_restituciones_prod where intento_id=a.intento_id;
 if casos<>registrados or previo>r.total_centavos then raise exception 'Cancelaciones previas sin desglose'; end if;
 return public.hila_saldo_dividir_devolucion_interno_prod(r.total_centavos,a.importe_centavos,previo::integer,p_elegible,
  p_comision,p_solucion,p_motivo,s.expira_en,p_aplicado_en);
end $fn$;

-- Aplicar al libro DESPUES de verificar la cancelación, en la MISMA transacción
-- que actualiza la reserva y el caso. La integración de casos debe garantizar
-- que la evidencia del proveedor se comprobó directamente, nunca desde el cliente.
-- No expone código en reintentos. No invocar desde el navegador.
create function public.hila_saldo_liquidar_fuentes_interno_prod(p_cancelacion_id uuid)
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
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and saldos_habilitados) then raise exception 'Saldo cerrado'; end if;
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
  tokens:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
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
  ||case when tokens is not null then jsonb_build_object('codigo',tokens) else '{}'::jsonb end;
end $fn$;
revoke all on function public.hila_saldo_liquidar_fuentes_interno_prod(uuid) from public,anon,authenticated,service_role;

-- Actualizar el helper de retención para que un saldo restituido se pueda usar.
-- Bajo el mismo bloqueo de saldo; la disponibilidad debe leerse después de
-- adquirirlo. Verificar una coincidencia exacta del código de la migración 015.
do $retencion$
declare original text; nueva text; anterior text:='select s.importe_centavos-coalesce(sum(importe_centavos) filter(where estado in (''retenido'',''consumido'')),0) into disponible from public.hila_saldo_aplicaciones_prod where saldo_id=s.id;';
begin
 select pg_get_functiondef('public.hila_saldo_retener_interno_prod(uuid,text,integer)'::regprocedure) into original;
 nueva:=replace(original,anterior,'disponible:=public.hila_saldo_importe_disponible_interno_prod(s.id);');
 if nueva=original then raise exception 'Version de retencion no coincide'; end if;
 execute nueva;
end $retencion$;

revoke all on function public.hila_saldo_dividir_devolucion_interno_prod(integer,integer,integer,integer,integer,text,text,timestamptz,timestamptz),
 public.hila_saldo_cotizar_fuentes_interno_prod(uuid,integer,integer,text,text,timestamptz),
 public.hila_saldo_importe_disponible_interno_prod(uuid) from public,anon,authenticated,service_role;

create or replace function public.hila_saldo_cotizar_interno_prod(p_salidas uuid[],p_cantidad integer,p_correo text,p_codigo text)
returns jsonb language plpgsql stable set search_path='' as $fn$
declare q jsonb; s public.hila_saldos_prod%rowtype; disponible bigint; total integer; aplicado integer;
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and ventas_habilitadas and saldos_habilitados)
 or p_codigo is null or p_codigo !~ '^[a-f0-9]{64}$'
 or p_correo is null or char_length(p_correo) not between 5 and 254 then
  return jsonb_build_object('ok',false,'error','Saldo no disponible.');
 end if;
 select v.* into s from public.hila_saldos_prod v
 join public.hila_cancelaciones_prod c on c.id=v.cancelacion_id
 join public.reservas r on r.id=c.reserva_id
 where v.codigo_hash=sha256(convert_to(p_codigo,'UTF8')) and lower(btrim(r.correo_comprador))=lower(btrim(p_correo))
 and c.estado='aplicado' and (
  (c.solicitud->>'solucion'='saldo' and c.importe_mp_centavos=0 and c.referencia_reembolso is null
   and not exists(select 1 from public.hila_saldo_restituciones_prod t where t.cancelacion_id=c.id))
  or exists(select 1 from public.hila_saldo_restituciones_prod t where t.cancelacion_id=c.id and t.saldo_nuevo_id=v.id
   and t.saldo_renovado_centavos::bigint+t.saldo_desde_efectivo_centavos=v.importe_centavos)
 )
 and v.expira_en>statement_timestamp();
 if not found then return jsonb_build_object('ok',false,'error','Saldo no disponible.'); end if;
 disponible:=public.hila_saldo_importe_disponible_interno_prod(s.id);
 if disponible is null or disponible<=0 then return jsonb_build_object('ok',false,'error','Saldo no disponible.'); end if;
 q:=public.hila_cotizar_dinamico(p_salidas,p_cantidad);
 if q->>'ok' is distinct from 'true' then return q; end if;
 total:=(q->>'total_centavos')::integer;
 aplicado:=least(total,disponible)::integer;
 return q||jsonb_build_object('saldo_disponible_centavos',disponible,'saldo_aplicado_centavos',aplicado,
 'importe_mp_centavos',total-aplicado,'saldo_restante_centavos',disponible-aplicado,'saldo_expira_en',s.expira_en);
end $fn$;
revoke all on function public.hila_saldo_cotizar_interno_prod(uuid[],integer,text,text) from public,anon,authenticated,service_role;

-- Regresión pura, sin datos personales, sin pagos externos.
do $pruebas$
declare x jsonb; v timestamptz:='2027-07-01 12:00:00-06'; antes timestamptz:='2027-06-20 12:00:00-06'; despues timestamptz:='2027-07-02 12:00:00-06';
begin
 x:=public.hila_saldo_dividir_devolucion_interno_prod(580000,180000,0,290000,10000,'reembolso','cliente',v,antes);
 if x->>'saldo_restituido_centavos'<>'90000' or x->>'reembolso_mp_base_centavos'<>'190000' or x->>'saldo_nuevo_centavos'<>'0' then raise exception 'Mixto parcial'; end if;
 x:=public.hila_saldo_dividir_devolucion_interno_prod(580000,180000,290000,290000,0,'reembolso','hila',v,despues);
 if x->>'saldo_renovado_centavos'<>'90000' or x->>'reembolso_mp_base_centavos'<>'200000' or (x->>'vigencia_nueva')::timestamptz<>'2028-01-02 12:00:00-06'::timestamptz then raise exception 'Renovacion HILA'; end if;
 x:=public.hila_saldo_dividir_devolucion_interno_prod(580000,180000,0,580000,0,'saldo','cliente',v,despues);
 if x->>'saldo_vencido_centavos'<>'180000' or x->>'saldo_desde_efectivo_centavos'<>'400000' or x->>'reembolso_mp_base_centavos'<>'0' then raise exception 'Vigencia original'; end if;
 x:=public.hila_saldo_dividir_devolucion_interno_prod(400000,400000,0,400000,1000,'reembolso','cliente',v,antes);
 if x->>'saldo_restituido_centavos'<>'400000' or x->>'comision_centavos'<>'0' or x->>'reembolso_mp_base_centavos'<>'0' then raise exception 'Saldo total no se convierte en efectivo'; end if;
 x:=public.hila_saldo_dividir_devolucion_interno_prod(400000,400000,0,0,1000,'reembolso','cliente',v,antes);
 if x->>'total_comercial_centavos'<>'0' or x->>'saldo_nuevo_centavos'<>'0' then raise exception 'Sin devolucion'; end if;
end $pruebas$;
commit;
