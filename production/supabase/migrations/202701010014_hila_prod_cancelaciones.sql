-- HILA PROD 014: motor de cancelaciones por lugar con conciliación financiera.
-- No ejecuta devoluciones ni abre interruptores. Reemplaza el prototipo 013 sin casos.
begin;
do $preflight$
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and not reembolsos_habilitados)
 or exists(select 1 from public.hila_reembolsos_prod)
 then raise exception 'Cerrar reembolsos y verificar que no hay casos del piloto 013'; end if;
end $preflight$;

-- La política se habilita solo tras aprobación explícita del negocio.
alter table public.hila_configuracion add column if not exists politica_cancelacion_prod text not null default 'pendiente' check(politica_cancelacion_prod in ('pendiente','comision_real'));
create table if not exists public.hila_comisiones_cancelacion_prod(
 reserva_id uuid primary key references public.reservas(id),
 importe_centavos integer not null check(importe_centavos>=0),
 evidencia text not null check(char_length(evidencia) between 4 and 150),
 operador_id uuid not null,
 registrado_en timestamptz not null default now()
);
alter table public.hila_comisiones_cancelacion_prod enable row level security;
revoke all on public.hila_comisiones_cancelacion_prod from public,anon,authenticated,service_role;
create table if not exists public.hila_cancelaciones_prod(
 id uuid primary key default gen_random_uuid(),
 reserva_id uuid not null references public.reservas(id),
 operador_id uuid not null,
 ejecutado_por uuid,
 descartado_por uuid,
 descartado_en timestamptz,
 orden_id text not null,
 pago_id text not null,
 referencia_externa text not null,
 solicitud jsonb not null,
 estimacion jsonb not null,
 importe_centavos integer not null check(importe_centavos>=0),
 precio_original_centavos integer not null check(precio_original_centavos>0),
 pagado_cliente_centavos integer not null check(pagado_cliente_centavos>=precio_original_centavos),
 mensualidades integer,
 estado text not null default 'preparado' check(estado in ('preparado','solicitado','aplicado','descartado')),
 creado_en timestamptz not null default clock_timestamp(),
 solicitado_en timestamptz,
 aplicado_en timestamptz,
 referencia_reembolso text unique,
 importe_mp_centavos integer,
 correo_estado text not null default 'pendiente' check(correo_estado in ('pendiente','enviando','aceptado','revision')),
 correo_proveedor text unique,
 check((estado='aplicado')=(aplicado_en is not null)),
 check(estado<>'aplicado' or (importe_centavos=0 and referencia_reembolso is null and importe_mp_centavos=0) or
 (importe_centavos>0 and referencia_reembolso is not null and importe_mp_centavos>=importe_centavos))
);
create unique index if not exists hila_cancelaciones_prod_una_pendiente on public.hila_cancelaciones_prod(reserva_id) where estado in ('preparado','solicitado');
alter table public.hila_cancelaciones_prod enable row level security;
revoke all on public.hila_cancelaciones_prod from public,anon,authenticated,service_role;
-- Retirar la ruta antigua que no aplicaba la política comercial.
revoke all on function public.hila_manager_reembolso_prod(uuid,integer,text),public.hila_reembolso_datos_prod(uuid,boolean),public.hila_reembolso_aplicar_prod(uuid,text,integer) from public,anon,authenticated,service_role;

create or replace function public.hila_cancelacion_autorizar_prod()
returns uuid language plpgsql stable security definer set search_path='' as $fn$
declare u uuid;
begin
 u:=public.hila_manager_autorizar();
 if not exists(select 1 from public.hila_manager_usuarios where usuario_id=u and activo and reembolsos_autorizados)
 then raise exception 'Operador no autorizado para cancelar' using errcode='42501'; end if;
 return u;
end $fn$;

-- Pure calculation based on original cents and the latest reconciled active-place balances.
-- Each attendee's discount is recalculated only when the customer removes experiences.
create or replace function public.hila_cancelacion_paso_prod(p_activos jsonb,p_salidas uuid[],p_numeros integer[],p_motivo text,p_fecha date,p_solucion text default 'reembolso')
returns jsonb language plpgsql immutable set search_path='' as $fn$
declare a jsonb; restos jsonb; base bigint; ajuste bigint; afectados bigint; saldo bigint; n integer;
begin
 if p_solucion is null or p_solucion not in ('reembolso','saldo') or (p_solucion='saldo' and p_motivo<>'cliente') or p_fecha is null or p_motivo is null or p_motivo not in ('cliente','hila','clima','cambio_hila')
 or coalesce(cardinality(p_salidas),0) not between 1 and 4 or coalesce(cardinality(p_numeros),0) not between 1 and 6
 or jsonb_typeof(p_activos) is distinct from 'array'
 or cardinality(p_salidas)<>(select count(distinct v) from unnest(p_salidas) v)
 or cardinality(p_numeros)<>(select count(distinct v) from unnest(p_numeros) v)
 then return jsonb_build_object('ok',false,'error','Seleccion invalida'); end if;
 if p_motivo<>'cliente' and exists(select 1 from jsonb_array_elements(p_activos) l where (l->>'salida_id')::uuid=any(p_salidas) and not((l->>'participante')::integer=any(p_numeros)))
 then return jsonb_build_object('ok',false,'error','Por decision de HILA incluye a todos los lugares activos de la salida.'); end if;
 with raw as (
  select *,salida_id=any(p_salidas) and participante=any(p_numeros) as afecta,
   case when p_motivo<>'cliente' or fecha-p_fecha>=15 or (p_solucion='saldo' and fecha-p_fecha>=8) then 100 when fecha-p_fecha>=8 then 50 else 0 end as pct
  from jsonb_to_recordset(p_activos) x(salida_id uuid,participante integer,nombre text,fecha date,bruto bigint,pagado_centavos bigint)
 ), m as (
  select *,round(pagado_centavos::numeric*pct/100)::bigint as elegible from raw
 ), rest as (
  select *,count(*) over(partition by participante) as quedan,sum(bruto) over(partition by participante order by salida_id rows unbounded preceding) as acum
  from m where not afecta
 ), tasas as (
  select *,case quedan when 2 then 5 when 3 then 8 when 4 then 10 else 0 end as tasa from rest
 ), nuevos as (
  select *,case when p_motivo='cliente' and participante=any(p_numeros)
   then (bruto-round(acum*tasa/100)+round((acum-bruto)*tasa/100))::bigint-pagado_centavos else 0 end as delta_raw
  from tasas
 ), limites as (
  select participante,sum(elegible) as limite from m where afecta group by participante
 ), distrib as (
  select n.*,greatest(0,delta_raw) as delta,least(coalesce(l.limite,0),greatest(0,sum(delta_raw) over(partition by n.participante))) as limite,
  coalesce(sum(greatest(0,delta_raw)) over(partition by n.participante order by salida_id rows between unbounded preceding and 1 preceding),0) as usado
  from nuevos n left join limites l using(participante)
 ), final as (
  select *,least(delta,greatest(0,limite-usado)) as extra from distrib
 )
 select (select jsonb_agg(jsonb_build_object('salida_id',salida_id,'participante',participante,'nombre',nombre,'fecha',fecha,'dias',fecha-p_fecha,'pagado_centavos',pagado_centavos,'porcentaje',pct,'base_centavos',elegible) order by fecha,salida_id,participante) from m where afecta),
 (select coalesce(jsonb_agg(jsonb_build_object('salida_id',salida_id,'participante',participante,'nombre',nombre,'fecha',fecha,'bruto',bruto,'pagado_centavos',pagado_centavos+extra) order by salida_id,participante),'[]'::jsonb) from final),
 (select count(*) from m where afecta),(select coalesce(sum(pagado_centavos),0) from m where afecta),
 (select coalesce(sum(elegible),0) from m where afecta),(select coalesce(sum(extra),0) from final),(select coalesce(sum(pagado_centavos+extra),0) from final)
 into a,restos,n,afectados,base,ajuste,saldo;
 if p_solucion='saldo' and exists(select 1 from jsonb_array_elements(a) x where (x->>'dias')::integer<8) then return jsonb_build_object('ok',false,'error','Saldo HILA no aplica con 7 dias o menos.'); end if;
 if n<>cardinality(p_salidas)*cardinality(p_numeros) then return jsonb_build_object('ok',false,'error','Seleccion incluye lugares cancelados o inexistentes.'); end if;
 if saldo+base-ajuste+(afectados-base) is distinct from (select sum((l->>'pagado_centavos')::bigint) from jsonb_array_elements(p_activos) l)
 then raise exception 'Saldo de cancelacion no concilia'; end if;
 return jsonb_build_object('ok',true,'ambiente','produccion','politica','HILA-PROD-v1','lineas',a,'restantes',restos,'lugares_afectados',n,
 'importe_afectado_centavos',afectados,'base_centavos',base,'ajuste_descuento_centavos',ajuste,'comision_centavos',0,
 'penalizacion_centavos',afectados-base,'total_estimado_centavos',base-ajuste,'saldo_activo_centavos',saldo);
end $fn$;

create or replace function public.hila_cancelacion_cotizar_interno_prod(p_reserva_id uuid,p_salidas uuid[],p_numeros integer[],p_motivo text,p_fecha date,p_comision integer,p_evidencia text,p_solucion text)
returns jsonb language plpgsql stable set search_path='' as $fn$
declare r public.reservas%rowtype; activos jsonb; anterior public.hila_cancelaciones_prod%rowtype; q jsonb; devuelto bigint; retenido bigint; fee bigint:=0; registrada public.hila_comisiones_cancelacion_prod%rowtype; hoy date:=(now() at time zone 'America/Mexico_City')::date;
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

-- Quote and prepare are authorized; preparation requires the exact quote from the UI.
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
 if p_solucion<>'reembolso' then return jsonb_build_object('ok',false,'error','Emision de saldo HILA pendiente de habilitar canje.'); end if;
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

create or replace function public.hila_manager_cancelacion_caso_prod(p_id uuid,p_accion text)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare c public.hila_cancelaciones_prod%rowtype; u uuid;
begin
 u:=public.hila_cancelacion_autorizar_prod();
 if p_accion not in ('consultar','iniciar','descartar') or p_accion is null then raise exception 'Accion incorrecta'; end if;
 select * into c from public.hila_cancelaciones_prod where id=p_id for update;
 if not found then return jsonb_build_object('ok',false,'error','Caso no encontrado'); end if;
 if p_accion='descartar' then
 if c.estado<>'preparado' then return jsonb_build_object('ok',false,'error','No se puede descartar una solicitud enviada.'); end if;
 update public.hila_cancelaciones_prod set estado='descartado',descartado_por=u,descartado_en=clock_timestamp() where id=c.id;
 c.estado:='descartado';
 elsif p_accion='iniciar' and c.estado='preparado' then update public.hila_cancelaciones_prod set ejecutado_por=u where id=c.id;
 end if;
 return jsonb_build_object('ok',true,'ambiente','produccion','id',c.id,'estado',c.estado,'importe_centavos',c.importe_centavos);
end $fn$;

-- Server-to-server: claim exactly once before any remote POST.
create or replace function public.hila_cancelacion_datos_prod(p_id uuid,p_reclamar boolean)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare c public.hila_cancelaciones_prod%rowtype; prev jsonb; claimed boolean:=false;
begin
 select * into c from public.hila_cancelaciones_prod where id=p_id for update;
 if not found or c.estado='descartado' then return jsonb_build_object('ok',false); end if;
 if p_reclamar and c.estado='preparado' and exists(select 1 from public.hila_configuracion where id and reembolsos_habilitados and politica_cancelacion_prod='comision_real')
 and exists(select 1 from public.hila_manager_usuarios where usuario_id=c.ejecutado_por and activo and reembolsos_autorizados)
 then update public.hila_cancelaciones_prod set estado='solicitado',solicitado_en=clock_timestamp() where id=c.id returning * into c; claimed:=true; end if;
 select coalesce(jsonb_agg(jsonb_build_object('referencia',referencia_reembolso,'importe',importe_mp_centavos) order by aplicado_en,id),'[]') into prev from public.hila_cancelaciones_prod where reserva_id=c.reserva_id and id<>c.id and estado='aplicado' and importe_centavos>0;
 return jsonb_build_object('ok',true,'ambiente','produccion','id',c.id,'estado',c.estado,'enviar',claimed,'orden_id',c.orden_id,'pago_id',c.pago_id,'referencia_externa',c.referencia_externa,'importe_centavos',c.importe_centavos,'precio_original_centavos',c.precio_original_centavos,'pagado_cliente_centavos',c.pagado_cliente_centavos,'mensualidades',c.mensualidades,'previos',prev,'devuelto_previo_centavos',(c.estimacion->>'devuelto_previo_centavos')::integer,'correo_estado',c.correo_estado,'importe_mp_centavos',c.importe_mp_centavos);
end $fn$;

-- Apply only after verified provider read (or verified no-charge operation).
create or replace function public.hila_cancelacion_aplicar_prod(p_id uuid,p_ref text,p_importe_mp integer)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare c public.hila_cancelaciones_prod%rowtype; r public.reservas%rowtype; n integer; devuelto bigint;
begin
 select * into c from public.hila_cancelaciones_prod where id=p_id;
 if not found then raise exception 'Caso inexistente'; end if;
 select * into strict r from public.reservas where id=c.reserva_id for update;
 select * into strict c from public.hila_cancelaciones_prod where id=p_id for update;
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

-- Private notification claim. Never undoes a confirmed cancellation if Resend fails.
create or replace function public.hila_cancelacion_correo_prod(p_id uuid,p_accion text,p_proveedor text)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare c public.hila_cancelaciones_prod%rowtype; destinatario text;
begin
 select * into c from public.hila_cancelaciones_prod where id=p_id and estado='aplicado' for update;
 if not found then return jsonb_build_object('ok',false); end if;
 if p_accion='reclamar' and c.correo_estado='pendiente' and exists(select 1 from public.hila_configuracion where id and correos_habilitados) then
 select correo_comprador into destinatario from public.reservas where id=c.reserva_id;
 if destinatario is null or destinatario !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then update public.hila_cancelaciones_prod set correo_estado='revision' where id=c.id; return jsonb_build_object('ok',true,'ambiente','produccion','correo_estado','revision'); end if;
 update public.hila_cancelaciones_prod set correo_estado='enviando' where id=c.id;
 return jsonb_build_object('ok',true,'ambiente','produccion','correo_estado','enviando','enviar',true,'destinatario',destinatario,'importe_centavos',c.importe_centavos,'importe_mp_centavos',c.importe_mp_centavos,'orden_id',c.orden_id,'lugares',(c.estimacion->>'lugares_afectados')::integer);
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
 'importe_centavos',c.importe_centavos,'precio_reserva_centavos',c.precio_original_centavos,'pagado_mp_centavos',c.pagado_cliente_centavos,'mensualidades_mp',c.mensualidades,'reembolso_mp_centavos',c.importe_mp_centavos,'aplicado_en',c.aplicado_en,'lugares_liberados',case when c.estado='aplicado' then (c.estimacion->>'lugares_afectados')::integer else null end,'correo_estado',c.correo_estado)) order by c.creado_en desc,c.id),'[]') from public.hila_cancelaciones_prod c where c.reserva_id=p_reserva_id;
$fn$;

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
 return q||jsonb_build_object('total_centavos',r.total_centavos,'orden_id',pago.orden_proveedor,'pagado_cliente_centavos',pago.pagado_cliente_centavos,'mensualidades',pago.mensualidades,'fecha_pago',(r.pagada_en at time zone 'America/Mexico_City')::date,'hoy',(now() at time zone 'America/Mexico_City')::date,'devuelto_centavos',v,'saldo_hila_centavos',r.total_centavos-v,'casos',public.hila_cancelaciones_historial_prod(r.id),'comision_registrada',(select jsonb_build_object('importe_centavos',importe_centavos,'evidencia',evidencia) from public.hila_comisiones_cancelacion_prod where reserva_id=r.id));
end $fn$;

revoke all on function public.hila_cancelacion_autorizar_prod(),public.hila_cancelacion_paso_prod(jsonb,uuid[],integer[],text,date,text),public.hila_cancelacion_cotizar_interno_prod(uuid,uuid[],integer[],text,date,integer,text,text),public.hila_cancelaciones_historial_prod(uuid),public.hila_manager_cancelacion_prod(uuid,uuid[],integer[],text,date,uuid,integer,date,integer,text,text),public.hila_manager_cancelacion_caso_prod(uuid,text),public.hila_manager_cancelacion_contexto_prod(uuid),public.hila_cancelacion_datos_prod(uuid,boolean),public.hila_cancelacion_aplicar_prod(uuid,text,integer),public.hila_cancelacion_correo_prod(uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_cancelacion_prod(uuid,uuid[],integer[],text,date,uuid,integer,date,integer,text,text),public.hila_manager_cancelacion_caso_prod(uuid,text),public.hila_manager_cancelacion_contexto_prod(uuid) to authenticated;
grant execute on function public.hila_cancelacion_datos_prod(uuid,boolean),public.hila_cancelacion_aplicar_prod(uuid,text,integer),public.hila_cancelacion_correo_prod(uuid,text,text) to service_role;
create or replace function public.hila_manager_panel()
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare filas jsonb; metricas jsonb; u uuid;
begin
 u:=public.hila_manager_autorizar();
 if exists(select 1 from public.reservas r where r.estado='pagada' and not exists(
  select 1 from public.hila_checkout_intentos i join public.pagos p on p.reserva_id=r.id and p.orden_proveedor=i.orden_id
  where i.reserva_id=r.id and i.estado='confirmado' and p.estado='aprobado' and p.verificado_en is not null and p.monto_centavos=r.total_centavos))
 then raise exception 'Hay compras pendientes de conciliacion administrativa'; end if;
 with recientes as (
  select r.*,i.orden_id from public.reservas r join public.hila_checkout_intentos i on i.reserva_id=r.id
  where r.estado in ('pagada','reembolsada','cancelada') and i.estado='confirmado' order by r.pagada_en desc,r.id limit 100
 )
 select coalesce(jsonb_agg(jsonb_build_object(
 'id',r.id,'orden_id',r.orden_id,'nombre_organizador',r.nombre_comprador,'cantidad',r.cantidad,'total_centavos',r.total_centavos,
 'pagada_en',r.pagada_en,'estado',r.estado,'cantidad_activa',(select count(*) from public.participantes p where p.reserva_id=r.id and exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo')),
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
 'apartados_pendientes',(select count(*) from public.reservas a where a.estado='pendiente')) into metricas
 from public.reservas r where r.estado in ('pagada','cancelada','reembolsada') and exists(select 1 from public.hila_checkout_intentos i where i.reserva_id=r.id and i.estado='confirmado');
 return jsonb_build_object('ok',true,'ambiente','produccion','reservas',filas,'metricas',metricas,'cancelaciones_habilitadas',((select reembolsos_habilitados and politica_cancelacion_prod='comision_real' from public.hila_configuracion where id) and exists(select 1 from public.hila_manager_usuarios where usuario_id=u and activo and reembolsos_autorizados)));
end $fn$;

create or replace function public.hila_manager_asistencia_prod(p_reserva_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare r public.reservas%rowtype; salidas jsonb; personas jsonb; u uuid;
begin
 u:=public.hila_manager_autorizar();
 select * into r from public.reservas where id=p_reserva_id and estado in ('pagada','reembolsada','cancelada') and exists(select 1 from public.hila_checkout_intentos i where i.reserva_id=p_reserva_id and i.estado='confirmado');
 if not found then return jsonb_build_object('ok',false,'error','Reserva no disponible.'); end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'nombre',e.nombre,'fecha',s.fecha_salida,'precio_centavos',d.precio_unitario_centavos) order by s.fecha_salida,s.id),'[]'::jsonb) into salidas
 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id where d.reserva_id=r.id;
 select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'numero',p.numero,'estado',case when not exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo') then 'cancelado' else p.estado end,
 'nombre_completo',case when p.estado='completado' then nullif(btrim(concat_ws(' ',p.nombre,p.apellido)),'') else null end,
 'registro_completo',p.estado='completado','ficha_disponible',public.hila_manager_ficha_disponible_prod(p.id,u),
 'salidas_canceladas',array(select l.salida_id from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='cancelado' order by l.salida_id)) order by p.numero),'[]'::jsonb) into personas
 from public.participantes p where p.reserva_id=r.id;
 if jsonb_array_length(personas)<>r.cantidad or jsonb_array_length(salidas)=0 or
 (select count(*) from public.hila_lugares where reserva_id=r.id)<>r.cantidad*jsonb_array_length(salidas)
 then return jsonb_build_object('ok',false,'error','Asignaciones pendientes de revision.'); end if;
 return jsonb_build_object('ok',true,'ambiente','produccion','estado_reserva',r.estado,'cancelacion_por_experiencia',true,
 'salidas',salidas,'participantes',personas,'casos',public.hila_cancelaciones_historial_prod(r.id));
end $fn$;



-- No-provider regression: exact discount and date boundaries. Failure rolls back installation.
do $test$
declare a jsonb; q jsonb; q2 jsonb; x uuid:='00000000-0000-4000-8000-000000000001'; y uuid:='00000000-0000-4000-8000-000000000002'; z uuid:='00000000-0000-4000-8000-000000000003'; w uuid:='00000000-0000-4000-8000-000000000004'; d date:='2035-06-15';
begin
 a:=jsonb_build_array(jsonb_build_object('salida_id',x,'participante',1,'nombre','A','fecha',d,'bruto',580000,'pagado_centavos',551000),
 jsonb_build_object('salida_id',y,'participante',1,'nombre','B','fecha',d,'bruto',580000,'pagado_centavos',551000));
 q:=public.hila_cancelacion_paso_prod(a,array[x],array[1],'cliente',d-15);
 if q->>'ok' is distinct from 'true' or (q->>'total_estimado_centavos')::integer<>522000 or (q->>'saldo_activo_centavos')::integer<>580000 then raise exception 'Error descuento 5%%'; end if;
 q2:=public.hila_cancelacion_paso_prod(q->'restantes',array[y],array[1],'cliente',d-15);
 if q2->>'ok' is distinct from 'true' or (q2->>'total_estimado_centavos')::integer<>580000 then raise exception 'Error devolucion sucesiva'; end if;
 q:=public.hila_cancelacion_paso_prod(a,array[x,y],array[1],'cliente',d-14);
 if (q->>'total_estimado_centavos')::integer<>551000 then raise exception 'Error 14 dias'; end if;
 q:=public.hila_cancelacion_paso_prod(a,array[x,y],array[1],'cliente',d-8);
 if (q->>'total_estimado_centavos')::integer<>551000 then raise exception 'Error 8 dias'; end if;
 q:=public.hila_cancelacion_paso_prod(a,array[x,y],array[1],'cliente',d-7);
 if (q->>'total_estimado_centavos')::integer<>0 or (q->>'penalizacion_centavos')::integer<>1102000 then raise exception 'Error 7 dias'; end if;
 q:=public.hila_cancelacion_paso_prod(a,array[x],array[1],'hila',d);
 if (q->>'total_estimado_centavos')::integer<>551000 or (q->>'ajuste_descuento_centavos')::integer<>0 then raise exception 'Error causa HILA'; end if;
 q:=public.hila_cancelacion_paso_prod(a,array[x,y],array[1],'cliente',d-8,'saldo');
 if (q->>'total_estimado_centavos')::integer<>1102000 then raise exception 'Error saldo 8 dias'; end if;
 q:=public.hila_cancelacion_paso_prod(a,array[x,y],array[1],'cliente',d-7,'saldo');
 if q->>'ok' is distinct from 'false' then raise exception 'Error saldo 7 dias'; end if;
 select jsonb_agg(jsonb_build_object('salida_id',v,'participante',1,'nombre','X','fecha',d,'bruto',580000,'pagado_centavos',533600)) into a from unnest(array[x,y,z]) v;
 q:=public.hila_cancelacion_paso_prod(a,array[x],array[1],'cliente',d-15);
 if (q->>'total_estimado_centavos')::integer<>498800 then raise exception 'Error descuento 8%%'; end if;
 select jsonb_agg(jsonb_build_object('salida_id',v,'participante',1,'nombre','X','fecha',d,'bruto',580000,'pagado_centavos',522000)) into a from unnest(array[x,y,z,w]) v;
 q:=public.hila_cancelacion_paso_prod(a,array[x],array[1],'cliente',d-15);
 if (q->>'total_estimado_centavos')::integer<>487200 then raise exception 'Error descuento 10%%'; end if;
 if has_function_privilege('authenticated','public.hila_cancelacion_datos_prod(uuid,boolean)','EXECUTE')
 or has_function_privilege('authenticated','public.hila_cancelacion_aplicar_prod(uuid,text,integer)','EXECUTE')
 or has_function_privilege('anon','public.hila_manager_cancelacion_prod(uuid,uuid[],integer[],text,date,uuid,integer,date,integer,text,text)','EXECUTE')
 or has_table_privilege('authenticated','public.hila_cancelaciones_prod','SELECT,INSERT,UPDATE,DELETE')
 then raise exception 'Permisos invalidos'; end if;
end $test$;
commit;
select 'HILA PROD: motor de cancelaciones instalado' as resultado,
 (select reembolsos_habilitados from public.hila_configuracion where id) as reembolsos_habilitados,
 (select politica_cancelacion_prod from public.hila_configuracion where id) as politica,
 (select count(*) from public.hila_cancelaciones_prod) as casos;
