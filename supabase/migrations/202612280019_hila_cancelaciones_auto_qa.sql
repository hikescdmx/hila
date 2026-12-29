-- HILA Manager QA: comisión no editable. Nunca inferir comisión por diferencia de importes.
-- La API Orders no documenta la comisión no recuperable; no se presume que sea cero.
begin;
select public.hila_checkout_qa_bloquear();

create or replace function public.hila_cancelacion_calcular_auto_qa(p_reserva_id uuid,p_salidas uuid[],p_numeros integer[],p_motivo text,p_solucion text,p_fecha_aviso date)
returns jsonb language plpgsql set search_path='' as $$
declare q jsonb; requiere boolean; previo integer;
begin
 -- El 0 interno permite calcular exclusivamente el máximo antes de comisión.
 -- No es una comisión confirmada y no se devuelve como tal cuando se requiere.
 q:=public.hila_cancelacion_calcular_qa(p_reserva_id,p_salidas,p_numeros,p_motivo,p_solucion,0,p_fecha_aviso);
 if q->>'ok' is distinct from 'true' then return q; end if;
 previo:=(q->>'total_estimado_centavos')::integer;
 requiere:=p_motivo='cliente' and p_solucion='reembolso' and exists(
   select 1 from jsonb_array_elements(q->'lineas') l where (l->>'dias')::integer>=15
 );
 q:=q||jsonb_build_object('politica','HILA-QA-v2','importe_antes_comision_centavos',previo,
 'comision_estado',case when requiere then 'pendiente_verificacion' else 'no_aplica' end);
 if requiere then
  return q||jsonb_build_object('comision_centavos',null,'total_estimado_centavos',null,'comision_fuente','sin_dato_verificado');
 end if;
 return q||jsonb_build_object('comision_fuente','politica');
end $$;
revoke all on function public.hila_cancelacion_calcular_auto_qa(uuid,uuid[],integer[],text,text,date) from public,anon,authenticated,service_role;

create or replace function public.hila_manager_cotizar_cancelacion_auto_qa(p_reserva_id uuid,p_salidas uuid[],p_numeros integer[],p_motivo text,p_solucion text,p_fecha_aviso date)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 perform public.hila_manager_autorizar_qa();
 return public.hila_cancelacion_calcular_auto_qa(p_reserva_id,p_salidas,p_numeros,p_motivo,p_solucion,p_fecha_aviso);
end $$;

create or replace function public.hila_manager_registrar_cancelacion_auto_qa(p_id uuid,p_reserva_id uuid,p_salidas uuid[],p_numeros integer[],p_motivo text,p_solucion text,p_fecha_aviso date,p_total_esperado_centavos integer,p_importe_previo_centavos integer,p_fecha_calculo date)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid; q jsonb; datos jsonb; anterior public.hila_cancelaciones_qa;
 fallo jsonb:=jsonb_build_object('ok',false,'ambiente','prueba');
begin
 u:=public.hila_manager_autorizar_qa();
 if p_id is null or p_reserva_id is null then return fallo||jsonb_build_object('error','Solicitud inválida.'); end if;
 perform pg_advisory_xact_lock(hashtextextended(p_reserva_id::text,180018));
 datos:=jsonb_build_object('salidas',p_salidas,'numeros',p_numeros,'motivo',p_motivo,'solucion',p_solucion,'fecha_aviso',p_fecha_aviso);
 select * into anterior from public.hila_cancelaciones_qa where id=p_id;
 if found then
  if anterior.reserva_id=p_reserva_id and anterior.solicitud=datos and anterior.operador=u and anterior.estado='pendiente_revision'
   and (anterior.estimacion->>'total_estimado_centavos')::integer is not distinct from p_total_esperado_centavos
   and (anterior.estimacion->>'importe_antes_comision_centavos')::integer=p_importe_previo_centavos
   and (anterior.estimacion->>'fecha_calculo')::date=p_fecha_calculo
  then return jsonb_build_object('ok',true,'ambiente','prueba','id',p_id); end if;
  return fallo||jsonb_build_object('error','Identificador utilizado. Vuelve a consultar la reserva.');
 end if;
 if exists(select 1 from public.hila_cancelaciones_qa where reserva_id=p_reserva_id and estado='pendiente_revision')
 then return fallo||jsonb_build_object('error','Ya existe una solicitud pendiente de esta reserva.'); end if;
 q:=public.hila_cancelacion_calcular_auto_qa(p_reserva_id,p_salidas,p_numeros,p_motivo,p_solucion,p_fecha_aviso);
 if q->>'ok'<>'true' then return q; end if;
 if (q->>'total_estimado_centavos')::integer is distinct from p_total_esperado_centavos or (q->>'importe_antes_comision_centavos')::integer is distinct from p_importe_previo_centavos or (q->>'fecha_calculo')::date is distinct from p_fecha_calculo
 then return fallo||jsonb_build_object('error','Cambió la estimación. Calcula nuevamente.'); end if;
 insert into public.hila_cancelaciones_qa(id,reserva_id,operador,solicitud,estimacion) values(p_id,p_reserva_id,u,datos,q);
 return jsonb_build_object('ok',true,'ambiente','prueba','id',p_id);
end $$;


-- Anula las RPC manuales anteriores: no pueden saltarse el nuevo flujo.
revoke all on function public.hila_manager_cotizar_cancelacion_qa(uuid,uuid[],integer[],text,text,integer,date),public.hila_manager_registrar_cancelacion_qa(uuid,uuid,uuid[],integer[],text,text,integer,date,integer,date) from public,anon,authenticated,service_role;
revoke all on function public.hila_manager_cotizar_cancelacion_auto_qa(uuid,uuid[],integer[],text,text,date),public.hila_manager_registrar_cancelacion_auto_qa(uuid,uuid,uuid[],integer[],text,text,date,integer,integer,date) from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_cotizar_cancelacion_auto_qa(uuid,uuid[],integer[],text,text,date),public.hila_manager_registrar_cancelacion_auto_qa(uuid,uuid,uuid[],integer[],text,text,date,integer,integer,date) to authenticated;

-- Pruebas de acceso y cálculo, sin alterar datos ni contactar al proveedor.
do $$
declare r public.reservas; q jsonb; ss uuid[]; nn integer[]; hoy date:=(now() at time zone 'America/Mexico_City')::date;
begin
 if has_function_privilege('authenticated','public.hila_manager_cotizar_cancelacion_qa(uuid,uuid[],integer[],text,text,integer,date)','EXECUTE')
 or has_function_privilege('authenticated','public.hila_manager_registrar_cancelacion_qa(uuid,uuid,uuid[],integer[],text,text,integer,date,integer,date)','EXECUTE')
 or has_function_privilege('anon','public.hila_manager_cotizar_cancelacion_auto_qa(uuid,uuid[],integer[],text,text,date)','EXECUTE')
 or has_function_privilege('anon','public.hila_manager_registrar_cancelacion_auto_qa(uuid,uuid,uuid[],integer[],text,text,date,integer,integer,date)','EXECUTE')
 or has_function_privilege('authenticated','public.hila_cancelacion_calcular_auto_qa(uuid,uuid[],integer[],text,text,date)','EXECUTE')
 then raise exception 'Permisos inesperados'; end if;
 select v.* into r from public.reservas v where (public.hila_cancelacion_reserva_qa(v.id)).id is not null order by v.pagada_en desc limit 1;
 if r.id is not null then
  select array_agg(salida_id order by salida_id) into ss from public.detalle_reserva where reserva_id=r.id;
  select array_agg(numero order by numero) into nn from public.participantes where reserva_id=r.id;
  q:=public.hila_cancelacion_calcular_auto_qa(r.id,ss,nn,'hila','reembolso',hoy);
  if q->>'ok' is distinct from 'true' or q->>'comision_estado' is distinct from 'no_aplica'
   or (q->>'total_estimado_centavos')::integer is distinct from r.total_centavos then raise exception 'Verificación de cancelación HILA fallida'; end if;
 end if;
 select v.* into r from public.reservas v where (public.hila_cancelacion_reserva_qa(v.id)).id is not null
 and exists(select 1 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id where d.reserva_id=v.id and s.fecha_salida-hoy>=15)
 order by v.pagada_en desc limit 1;
 if r.id is not null then
  select array_agg(d.salida_id order by d.salida_id) into ss from public.detalle_reserva d join public.salidas s on s.id=d.salida_id where d.reserva_id=r.id and s.fecha_salida-hoy>=15;
  select array_agg(numero order by numero) into nn from public.participantes where reserva_id=r.id;
  q:=public.hila_cancelacion_calcular_auto_qa(r.id,ss,nn,'cliente','reembolso',hoy);
  if q->>'ok' is distinct from 'true' or q->>'comision_estado' is distinct from 'pendiente_verificacion'
   or q->>'comision_centavos' is not null or q->>'total_estimado_centavos' is not null or q->>'importe_antes_comision_centavos' is null
  then raise exception 'No debe inferirse comisión ni reembolso final'; end if;
  q:=public.hila_cancelacion_calcular_auto_qa(r.id,ss,nn,'cliente','saldo',hoy);
  if q->>'ok' is distinct from 'true' or q->>'comision_estado' is distinct from 'no_aplica' or q->>'total_estimado_centavos' is null
  then raise exception 'Verificación de saldo fallida'; end if;
 end if;
 perform public.hila_checkout_qa_bloquear();
end $$;
commit;
select 'Cálculo automático QA instalado. Sin deducciones inventadas ni movimientos de dinero.' as resultado,
 (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
