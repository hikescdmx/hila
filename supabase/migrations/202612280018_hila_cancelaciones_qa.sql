-- HILA Manager: solicitudes de cancelación y estimaciones QA. No altera pagos ni cupos.
begin;
select public.hila_checkout_qa_bloquear();

create table if not exists public.hila_cancelaciones_qa (
 id uuid primary key,
 reserva_id uuid not null references public.reservas(id),
 operador uuid not null,
 creado_en timestamptz not null default now(),
 estado text not null default 'pendiente_revision' check(estado in ('pendiente_revision','descartada')),
 solicitud jsonb not null,
 estimacion jsonb not null,
 descartada_en timestamptz,
 descartada_por uuid
);
create unique index if not exists hila_cancelacion_una_pendiente_qa
 on public.hila_cancelaciones_qa(reserva_id) where estado='pendiente_revision';
alter table public.hila_cancelaciones_qa enable row level security;
revoke all on public.hila_cancelaciones_qa from public,anon,authenticated,service_role;

-- Compra elegible: usa los mismos criterios de HILA Manager.
create or replace function public.hila_cancelacion_reserva_qa(p_reserva_id uuid)
returns public.reservas language sql stable set search_path='' as $$
 select r.* from public.reservas r
 join public.intentos_checkout_qa i on i.id=r.id and i.confirmado_en is not null
 where r.id=p_reserva_id and r.es_prueba and r.estado='pagada'
 and exists(select 1 from public.pagos p where p.reserva_id=r.id and p.estado='aprobado'
 and p.verificado_en is not null and p.referencia_proveedor=i.orden_id and p.monto_centavos=r.total_centavos)
$$;
revoke all on function public.hila_cancelacion_reserva_qa(uuid) from public,anon,authenticated,service_role;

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
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'estado',c.estado,'creado_en',c.creado_en,'solicitud',c.solicitud,'estimacion',c.estimacion) order by c.creado_en desc),'[]') into casos
 from (select * from public.hila_cancelaciones_qa where reserva_id=r.id order by creado_en desc limit 20) c;
 return jsonb_build_object('ok',true,'ambiente','prueba','total_centavos',r.total_centavos,'fecha_pago',(r.pagada_en at time zone 'America/Mexico_City')::date,'hoy',(now() at time zone 'America/Mexico_City')::date,'salidas',salidas,'participantes',personas,'casos',casos);
end $$;

create or replace function public.hila_cancelacion_calcular_qa(p_reserva_id uuid,p_salidas uuid[],p_numeros integer[],p_motivo text,p_solucion text,p_comision_centavos integer,p_fecha_aviso date)
returns jsonb language plpgsql set search_path='' as $$
declare r public.reservas; fallo jsonb:=jsonb_build_object('ok',false,'ambiente','prueba');
 hoy date:=(now() at time zone 'America/Mexico_City')::date;
 bruto bigint; pagado bigint; afectado bigint; base bigint; ajuste bigint; temprano bigint; tarde integer; comision integer; total bigint; lineas jsonb; n integer;
begin
 r:=public.hila_cancelacion_reserva_qa(p_reserva_id);
 if r.id is null then return fallo||jsonb_build_object('error','Reserva QA no elegible.'); end if;
 if p_fecha_aviso is null or p_fecha_aviso>hoy or p_fecha_aviso<(r.pagada_en at time zone 'America/Mexico_City')::date then return fallo||jsonb_build_object('error','Fecha de aviso inválida: debe estar entre el pago y hoy.'); end if;
 if coalesce(cardinality(p_salidas),0) not between 1 and 4 or coalesce(cardinality(p_numeros),0) not between 1 and 6
 or p_motivo is null or p_motivo not in ('cliente','hila','clima','cambio_hila')
 or p_solucion is null or p_solucion not in ('reembolso','saldo')
 or p_motivo<>'cliente' and p_solucion<>'reembolso'
 then return fallo||jsonb_build_object('error','Revisa la selección y el motivo.'); end if;
 select count(*) into n from public.detalle_reserva where reserva_id=r.id and salida_id=any(p_salidas);
 if n<>cardinality(p_salidas) then return fallo||jsonb_build_object('error','Selecciona salidas válidas sin repetir.'); end if;
 select count(*) into n from public.participantes where reserva_id=r.id and numero=any(p_numeros);
 if n<>cardinality(p_numeros) or (p_motivo<>'cliente' and n<>r.cantidad) then return fallo||jsonb_build_object('error','Selecciona participantes válidos. Por decisión de HILA se incluye a todo el grupo de la salida.'); end if;
 -- Se reparte el descuento original en centavos mediante acumulados; el total coincide exactamente.
 with raw as (
  select d.salida_id,s.fecha_salida,e.nombre,g.numero,d.precio_unitario_centavos::bigint as b,
   (d.salida_id=any(p_salidas) and g.numero=any(p_numeros)) as afecta,
   s.fecha_salida-p_fecha_aviso as dias
  from public.detalle_reserva d join public.salidas s on s.id=d.salida_id
   join public.experiencias e on e.id=s.experiencia_id cross join generate_series(1,r.cantidad) g(numero)
  where d.reserva_id=r.id
 ), acumulado as (
  select *,sum(b) over(order by salida_id,numero rows unbounded preceding) as acum from raw
 ), netos as (
  select *, (b-round(acum*r.descuento_pct/100)+round((acum-b)*r.descuento_pct/100))::bigint as neto from acumulado
 ), calculo as (
  select *,case when p_motivo<>'cliente' or dias>=15 or (p_solucion='saldo' and dias>=8) then 100 when dias>=8 then 50 else 0 end as pct from netos
 ), restantes as (
  select numero, count(*) filter(where not afecta) as quedan,
   coalesce(sum(b) filter(where not afecta),0) as b_restante,
   coalesce(sum(neto) filter(where not afecta),0) as n_restante
  from calculo where numero=any(p_numeros) group by numero
 ), diferencias as (
  select coalesce(sum(greatest(0,b_restante-round(b_restante*(case quedan when 2 then 5 when 3 then 8 when 4 then 10 else 0 end)/100)-n_restante)),0)::bigint as delta from restantes
 )
 select sum(b),sum(neto),sum(neto) filter(where afecta),
 sum(round(neto::numeric*pct/100)) filter(where afecta),
 (select delta from diferencias),
 coalesce(sum(neto) filter(where afecta and dias>=15),0),
 count(*) filter(where afecta and dias<=7),
 jsonb_agg(jsonb_build_object('salida_id',salida_id,'nombre',nombre,'fecha',fecha_salida,'participante',numero,'dias',dias,'pagado_centavos',neto,'porcentaje',pct,'base_centavos',round(neto::numeric*pct/100)) order by fecha_salida,salida_id,numero) filter(where afecta)
 into bruto,pagado,afectado,base,ajuste,temprano,tarde,lineas from calculo;
 if bruto is distinct from r.subtotal_centavos::bigint or pagado is distinct from r.total_centavos::bigint or afectado is null
 then return fallo||jsonb_build_object('error','La compra original no cuadra. Requiere revisión manual.'); end if;
 if p_solucion='saldo' and tarde>0 then return fallo||jsonb_build_object('error','El saldo HILA no aplica a lugares con 7 días o menos. Selecciona otras fechas o reembolso.'); end if;
 if p_motivo='cliente' and p_solucion='reembolso' and temprano>0 then
  if p_comision_centavos is null or p_comision_centavos<0 or p_comision_centavos>temprano
  then return fallo||jsonb_build_object('error','Indica la comisión real aplicable a los lugares de 15 días o más. Solo escribe 0 si verificaste que no aplica.'); end if;
  comision:=p_comision_centavos;
 else
  if coalesce(p_comision_centavos,0)<>0 then return fallo||jsonb_build_object('error','En esta selección no se deduce comisión.'); end if;
  comision:=0;
 end if;
 -- No se recalcula descuento cuando el cambio es responsabilidad de HILA.
 if p_motivo<>'cliente' then ajuste:=0; end if;
 total:=greatest(0,base-ajuste-comision);
 return jsonb_build_object('ok',true,'ambiente','prueba','politica','HILA-QA-v1','fecha_calculo',hoy,'fecha_aviso',p_fecha_aviso,
 'solucion',p_solucion,'importe_afectado_centavos',afectado,'base_centavos',base,
 'ajuste_descuento_centavos',ajuste,'comision_centavos',comision,'total_estimado_centavos',total,
 'lugares_afectados',jsonb_array_length(lineas),'lineas',lineas,
 'vigencia_meses',case when p_solucion='saldo' then 6 else null end);
end $$;
revoke all on function public.hila_cancelacion_calcular_qa(uuid,uuid[],integer[],text,text,integer,date) from public,anon,authenticated,service_role;

create or replace function public.hila_manager_cotizar_cancelacion_qa(p_reserva_id uuid,p_salidas uuid[],p_numeros integer[],p_motivo text,p_solucion text,p_comision_centavos integer,p_fecha_aviso date)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 perform public.hila_manager_autorizar_qa();
 return public.hila_cancelacion_calcular_qa(p_reserva_id,p_salidas,p_numeros,p_motivo,p_solucion,p_comision_centavos,p_fecha_aviso);
end $$;

create or replace function public.hila_manager_registrar_cancelacion_qa(p_id uuid,p_reserva_id uuid,p_salidas uuid[],p_numeros integer[],p_motivo text,p_solucion text,p_comision_centavos integer,p_fecha_aviso date,p_total_esperado_centavos integer,p_fecha_calculo date)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid; q jsonb; datos jsonb; anterior public.hila_cancelaciones_qa;
 fallo jsonb:=jsonb_build_object('ok',false,'ambiente','prueba');
begin
 u:=public.hila_manager_autorizar_qa();
 if p_id is null or p_reserva_id is null then return fallo||jsonb_build_object('error','Solicitud inválida.'); end if;
 perform pg_advisory_xact_lock(hashtextextended(p_reserva_id::text,180018));
 datos:=jsonb_build_object('salidas',p_salidas,'numeros',p_numeros,'motivo',p_motivo,'solucion',p_solucion,'comision_centavos',p_comision_centavos,'fecha_aviso',p_fecha_aviso);
 select * into anterior from public.hila_cancelaciones_qa where id=p_id;
 if found then
  if anterior.reserva_id=p_reserva_id and anterior.solicitud=datos and anterior.operador=u and anterior.estado='pendiente_revision'
   and (anterior.estimacion->>'total_estimado_centavos')::integer=p_total_esperado_centavos
   and (anterior.estimacion->>'fecha_calculo')::date=p_fecha_calculo
  then return jsonb_build_object('ok',true,'ambiente','prueba','id',p_id); end if;
  return fallo||jsonb_build_object('error','Identificador utilizado. Vuelve a consultar la reserva.');
 end if;
 if exists(select 1 from public.hila_cancelaciones_qa where reserva_id=p_reserva_id and estado='pendiente_revision')
 then return fallo||jsonb_build_object('error','Ya existe una solicitud pendiente de esta reserva.'); end if;
 q:=public.hila_cancelacion_calcular_qa(p_reserva_id,p_salidas,p_numeros,p_motivo,p_solucion,p_comision_centavos,p_fecha_aviso);
 if q->>'ok'<>'true' then return q; end if;
 if (q->>'total_estimado_centavos')::integer is distinct from p_total_esperado_centavos or (q->>'fecha_calculo')::date is distinct from p_fecha_calculo
 then return fallo||jsonb_build_object('error','Cambió la estimación. Calcula nuevamente.'); end if;
 insert into public.hila_cancelaciones_qa(id,reserva_id,operador,solicitud,estimacion) values(p_id,p_reserva_id,u,datos,q);
 return jsonb_build_object('ok',true,'ambiente','prueba','id',p_id);
end $$;

create or replace function public.hila_manager_descartar_cancelacion_qa(p_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid; rid uuid;
begin
 u:=public.hila_manager_autorizar_qa();
 select reserva_id into rid from public.hila_cancelaciones_qa where id=p_id;
 if rid is null then return jsonb_build_object('ok',false,'ambiente','prueba','error','Solicitud inexistente.'); end if;
 perform pg_advisory_xact_lock(hashtextextended(rid::text,180018));
 update public.hila_cancelaciones_qa set estado='descartada',descartada_en=now(),descartada_por=u where id=p_id and estado='pendiente_revision';
 return jsonb_build_object('ok',true,'ambiente','prueba');
end $$;

revoke all on function public.hila_manager_cancelacion_contexto_qa(uuid),public.hila_manager_cotizar_cancelacion_qa(uuid,uuid[],integer[],text,text,integer,date),public.hila_manager_registrar_cancelacion_qa(uuid,uuid,uuid[],integer[],text,text,integer,date,integer,date),public.hila_manager_descartar_cancelacion_qa(uuid) from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_cancelacion_contexto_qa(uuid),public.hila_manager_cotizar_cancelacion_qa(uuid,uuid[],integer[],text,text,integer,date),public.hila_manager_registrar_cancelacion_qa(uuid,uuid,uuid[],integer[],text,text,integer,date,integer,date),public.hila_manager_descartar_cancelacion_qa(uuid) to authenticated;

-- Verificación sin escribir reservas ni solicitudes, ni llamar a Mercado Pago.
do $$
declare r public.reservas; q jsonb; ss uuid[]; nn integer[];
begin
 if has_table_privilege('authenticated','public.hila_cancelaciones_qa','SELECT,INSERT,UPDATE,DELETE')
 or has_function_privilege('anon','public.hila_manager_cancelacion_contexto_qa(uuid)','EXECUTE')
 or has_function_privilege('anon','public.hila_manager_registrar_cancelacion_qa(uuid,uuid,uuid[],integer[],text,text,integer,date,integer,date)','EXECUTE')
 or has_function_privilege('authenticated','public.hila_cancelacion_calcular_qa(uuid,uuid[],integer[],text,text,integer,date)','EXECUTE')
 then raise exception 'Permisos inesperados'; end if;
 select v.* into r from public.reservas v where (public.hila_cancelacion_reserva_qa(v.id)).id is not null order by v.pagada_en desc limit 1;
 if r.id is not null then
  select array_agg(salida_id order by salida_id) into ss from public.detalle_reserva where reserva_id=r.id;
  select array_agg(numero order by numero) into nn from public.participantes where reserva_id=r.id;
  q:=public.hila_cancelacion_calcular_qa(r.id,ss,nn,'hila','reembolso',0,(now() at time zone 'America/Mexico_City')::date);
  if q->>'ok' is distinct from 'true' or (q->>'total_estimado_centavos')::integer is distinct from r.total_centavos
  then raise exception 'Verificación del importe completo no coincidente'; end if;
 end if;
 perform public.hila_checkout_qa_bloquear();
end $$;
commit;
select 'Gestión de cancelaciones QA instalada. Sin reembolsos ni cambios en cupos.' as resultado,
 (select count(*) from public.hila_cancelaciones_qa where estado='pendiente_revision') as solicitudes_pendientes,
 (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
