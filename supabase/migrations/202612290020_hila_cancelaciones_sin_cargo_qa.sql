-- HILA QA v3: no se traslada comisión al comprador en la estimación.
-- Propuesta autorizada solo en QA; la recuperación de comisiones MP y el cumplimiento
-- legal se validarán antes de producción. No ejecuta pagos, reembolsos ni libera cupos.
begin;
select public.hila_checkout_qa_bloquear();

create or replace function public.hila_cancelacion_porcentaje_qa(p_dias integer,p_motivo text,p_solucion text)
returns integer language sql immutable strict set search_path='' as $$
 select case when p_motivo<>'cliente' or p_dias>=15 or (p_solucion='saldo' and p_dias>=8)
 then 100 when p_dias>=8 then 50 else 0 end
$$;
revoke all on function public.hila_cancelacion_porcentaje_qa(integer,text,text) from public,anon,authenticated,service_role;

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
  select *,public.hila_cancelacion_porcentaje_qa(dias,p_motivo,p_solucion) as pct from netos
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


-- Conserva la firma de la RPC actual y la trazabilidad de casos v1/v2.
create or replace function public.hila_cancelacion_calcular_auto_qa(p_reserva_id uuid,p_salidas uuid[],p_numeros integer[],p_motivo text,p_solucion text,p_fecha_aviso date)
returns jsonb language plpgsql set search_path='' as $$
declare q jsonb; importe integer;
begin
 q:=public.hila_cancelacion_calcular_qa(p_reserva_id,p_salidas,p_numeros,p_motivo,p_solucion,0,p_fecha_aviso);
 if q->>'ok' is distinct from 'true' then return q; end if;
 importe:=(q->>'total_estimado_centavos')::integer;
 -- Cero es la deducción de la política comercial simulada, NO una comisión confirmada de Mercado Pago.
 return q||jsonb_build_object('politica','HILA-QA-v3','importe_antes_comision_centavos',importe,
  'comision_estado','no_aplica','comision_centavos',0,'comision_fuente','politica_comercial_qa',
  'comision_mp_verificada',false);
end $$;
revoke all on function public.hila_cancelacion_calcular_auto_qa(uuid,uuid[],integer[],text,text,date) from public,anon,authenticated,service_role;

-- Pruebas exactas de los límites y comprobación con compra QA existente, sin escrituras.
do $$
declare r public.reservas; q jsonb; ss uuid[]; nn integer[]; hoy date:=(now() at time zone 'America/Mexico_City')::date;
begin
 if exists(select 1 from (values
   (15,'cliente','reembolso',100),(14,'cliente','reembolso',50),(8,'cliente','reembolso',50),
   (7,'cliente','reembolso',0),(0,'cliente','reembolso',0),(-1,'cliente','reembolso',0),
   (15,'cliente','saldo',100),(14,'cliente','saldo',100),(8,'cliente','saldo',100),(7,'cliente','saldo',0),
   (0,'hila','reembolso',100),(0,'clima','reembolso',100),(0,'cambio_hila','reembolso',100)
 ) v(dias,motivo,solucion,esperado) where public.hila_cancelacion_porcentaje_qa(v.dias,v.motivo,v.solucion) is distinct from v.esperado)
 then raise exception 'Límites de política no coinciden'; end if;
 if has_function_privilege('authenticated','public.hila_cancelacion_calcular_auto_qa(uuid,uuid[],integer[],text,text,date)','EXECUTE')
 or has_function_privilege('authenticated','public.hila_manager_cotizar_cancelacion_qa(uuid,uuid[],integer[],text,text,integer,date)','EXECUTE')
 or has_function_privilege('anon','public.hila_manager_cotizar_cancelacion_auto_qa(uuid,uuid[],integer[],text,text,date)','EXECUTE')
 then raise exception 'Permisos de cancelación inesperados'; end if;
 select v.* into r from public.reservas v where (public.hila_cancelacion_reserva_qa(v.id)).id is not null order by v.pagada_en desc limit 1;
 if r.id is not null then
  select array_agg(salida_id order by salida_id) into ss from public.detalle_reserva where reserva_id=r.id;
  select array_agg(numero order by numero) into nn from public.participantes where reserva_id=r.id;
  q:=public.hila_cancelacion_calcular_auto_qa(r.id,ss,nn,'hila','reembolso',hoy);
  if q->>'ok' is distinct from 'true' or q->>'politica' is distinct from 'HILA-QA-v3' or (q->>'total_estimado_centavos')::integer is distinct from r.total_centavos
    or (q->>'comision_centavos')::integer is distinct from 0 then raise exception 'Importe HILA no coincide'; end if;
 end if;
 select v.* into r from public.reservas v where (public.hila_cancelacion_reserva_qa(v.id)).id is not null
  and exists(select 1 from public.detalle_reserva d where d.reserva_id=v.id)
  and not exists(select 1 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id where d.reserva_id=v.id and s.fecha_salida-hoy<15)
 order by v.pagada_en desc limit 1;
 if r.id is not null then
  select array_agg(salida_id order by salida_id) into ss from public.detalle_reserva where reserva_id=r.id;
  select array_agg(numero order by numero) into nn from public.participantes where reserva_id=r.id;
  q:=public.hila_cancelacion_calcular_auto_qa(r.id,ss,nn,'cliente','reembolso',hoy);
  if q->>'ok' is distinct from 'true' or (q->>'total_estimado_centavos')::integer is distinct from r.total_centavos
   or (q->>'comision_centavos')::integer is distinct from 0 or q->>'comision_mp_verificada' is distinct from 'false'
  then raise exception 'Reembolso anticipado QA no coincide'; end if;
 end if;
 perform public.hila_checkout_qa_bloquear();
end $$;
commit;
select 'Política QA v3 instalada: cancelación anticipada sin deducción.' as resultado,
 '13 casos de porcentaje verificados' as pruebas,
 (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
