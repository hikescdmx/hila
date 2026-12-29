-- Auditoría de cancelaciones HILA QA: una sola consulta de lectura, sin datos personales.
-- No llama a Mercado Pago, no crea órdenes ni modifica reservas.
with
limites(dias,motivo,solucion,esperado) as (values
 (15,'cliente','reembolso',100),(14,'cliente','reembolso',50),(8,'cliente','reembolso',50),
 (7,'cliente','reembolso',0),(0,'cliente','reembolso',0),(-1,'cliente','reembolso',0),
 (15,'cliente','saldo',100),(14,'cliente','saldo',100),(8,'cliente','saldo',100),(7,'cliente','saldo',0),
 (0,'hila','reembolso',100),(0,'clima','reembolso',100),(0,'cambio_hila','reembolso',100)),
compras as materialized (
 select r.*, array(select d.salida_id from public.detalle_reserva d where d.reserva_id=r.id order by d.salida_id) ss,
 array(select p.numero from public.participantes p where p.reserva_id=r.id order by p.numero) nn
 from public.reservas r where (public.hila_cancelacion_reserva_qa(r.id)).id is not null
 and not exists(select 1 from public.hila_reembolsos_qa f where f.reserva_id=r.id)
),
cotizaciones as materialized (
 select r.id,r.total_centavos,cardinality(r.ss)*cardinality(r.nn) lugares,
 public.hila_cancelacion_calcular_auto_qa(r.id,r.ss,r.nn,'hila','reembolso',(r.pagada_en at time zone 'America/Mexico_City')::date) q
 from compras r
),
tempranas as materialized (
 select r.id,r.total_centavos,r.nn,
 public.hila_cancelacion_calcular_auto_qa(r.id,r.ss,r.nn,'cliente','reembolso',(r.pagada_en at time zone 'America/Mexico_City')::date) q,
 case when cardinality(r.nn)>1 then public.hila_cancelacion_calcular_auto_qa(r.id,r.ss,array[r.nn[1]],'cliente','reembolso',(r.pagada_en at time zone 'America/Mexico_City')::date) end parcial
 from compras r where not exists(select 1 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id
 where d.reserva_id=r.id and s.fecha_salida-(r.pagada_en at time zone 'America/Mexico_City')::date<15)
),
reembolsos as materialized (
 select f.*,c.estimacion,c.solicitud,c.reserva_id reserva_solicitud,r.estado estado_reserva,r.es_prueba,r.total_centavos,
 (select count(*) from public.hila_cupos_cancelados_qa k where k.solicitud_id=f.solicitud_id) cupos,
 (select count(*) from public.pagos p where p.reserva_id=f.reserva_id) pagos,
 (select count(*) from public.pagos p where p.reserva_id=f.reserva_id and p.referencia_proveedor=f.orden_id and p.monto_centavos=r.total_centavos and p.verificado_en is not null and p.estado=case when r.estado='reembolsada' and f.aplicado_en is not null then 'reembolsado' else 'aprobado' end) pago_valido
 from public.hila_reembolsos_qa f left join public.hila_cancelaciones_qa c on c.id=f.solicitud_id left join public.reservas r on r.id=f.reserva_id
),
catalogo as materialized (select * from public.hila_catalogo_datos_qa()),
controles(n,control,comprobados,incidencias,nivel) as (
 select 1,'Aislamiento QA: ventas y reservas reales',1::bigint,(select count(*) from public.salidas where venta_habilitada)+(select count(*) from public.reservas where not es_prueba),'error'
 union all select 2,'Límites de la política de cancelación',count(*),count(*) filter(where public.hila_cancelacion_porcentaje_qa(dias,motivo,solucion) is distinct from esperado),'error' from limites
 union all select 3,'Cancelación HILA: 100% y cupos completos',count(*),count(*) filter(where q->>'ok' is distinct from 'true' or (q->>'total_estimado_centavos')::integer is distinct from total_centavos or (q->>'lugares_afectados')::integer is distinct from lugares or (q->>'comision_centavos')::integer is distinct from 0),'error' from cotizaciones
 union all select 4,'Cliente 15+ días: 100%, sin penalización',count(*),count(*) filter(where q->>'ok' is distinct from 'true' or (q->>'total_estimado_centavos')::integer is distinct from total_centavos or (q->>'comision_centavos')::integer is distinct from 0),'error' from tempranas
 union all select 5,'Parcial 15+ días: importe neto de un participante',count(*),count(*) filter(where parcial->>'ok' is distinct from 'true' or (parcial->>'total_estimado_centavos')::bigint is distinct from (select sum((l->>'pagado_centavos')::bigint) from jsonb_array_elements(q->'lineas') l where (l->>'participante')::integer=nn[1])),'error' from tempranas where cardinality(nn)>1
 union all select 6,'Reembolsos: vínculo reserva, orden y único pago',count(*),count(*) filter(where es_prueba is distinct from true or reserva_solicitud is distinct from reserva_id or precio_reserva_centavos is distinct from total_centavos or (estimacion->>'total_estimado_centavos')::integer is distinct from importe_centavos or pagos<>1 or pago_valido<>1 or not exists(select 1 from public.intentos_checkout_qa i where i.id=reembolsos.reserva_id and i.orden_id=reembolsos.orden_id and i.confirmado_en is not null and i.total_centavos=reembolsos.total_centavos)),'error' from reembolsos
 union all select 7,'Confirmados: referencia, fecha e importe conciliados',count(*),count(*) filter(where referencia_reembolso is null or confirmado_en is null or reembolso_mp_centavos is null or transaccion_mp_id is null or (reembolso_mp_centavos<>importe_centavos and (tipo='parcial' or reembolso_mp_centavos is distinct from pagado_mp_centavos))),'error' from reembolsos where estado='confirmado'
 union all select 8,'Cupos recuperados: estado, cantidad y pago',count(*),count(*) filter(where estado<>'confirmado' or lugares_liberados is distinct from (estimacion->>'lugares_afectados')::integer or (tipo='total' and (estado_reserva<>'reembolsada' or cupos<>0)) or (tipo='parcial' and (estado_reserva not in ('pagada','reembolsada') or cupos<>lugares_liberados))),'error' from reembolsos where aplicado_en is not null
 union all select 9,'Cupos parciales: solo participantes y salidas seleccionados',count(*),count(*) filter(where f.solicitud_id is null or f.reserva_id<>k.reserva_id or f.tipo<>'parcial' or f.aplicado_en is null or not coalesce((f.solicitud->'salidas') ? k.salida_id::text,false) or not coalesce((f.solicitud->'numeros') @> jsonb_build_array(k.numero),false)),'error' from public.hila_cupos_cancelados_qa k left join reembolsos f on f.solicitud_id=k.solicitud_id
 union all select 10,'Participantes cancelados: registro de lugares y acceso bloqueado',count(*),count(*) filter(where (select count(*) from public.hila_cupos_cancelados_qa k where k.reserva_id=p.reserva_id and k.numero=p.numero)<>(select count(*) from public.detalle_reserva d where d.reserva_id=p.reserva_id) or public.hila_acceso_prueba_elegible(p.id) is distinct from false),'error' from public.participantes p where p.cancelado_qa
 union all select 11,'Lugares cancelados: participante solo se bloquea si no tiene experiencias activas',count(*),count(*) filter(where not exists(select 1 from public.participantes p where p.reserva_id=k.reserva_id and p.numero=k.numero and p.cancelado_qa=((select count(*) from public.hila_cupos_cancelados_qa k2 where k2.reserva_id=p.reserva_id and k2.numero=p.numero)=(select count(*) from public.detalle_reserva d where d.reserva_id=p.reserva_id)))),'error' from public.hila_cupos_cancelados_qa k
 union all select 12,'Inventario publicado: coincide con lugares pagados netos',count(*),count(*) filter(where c.reservados is distinct from (select coalesce(sum(d.cantidad),0) from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=coalesce(pub.salida_base_id,c.salida_id) and r.es_prueba and r.estado='pagada')-(select count(*) from public.hila_cupos_cancelados_qa k join public.reservas r on r.id=k.reserva_id where k.salida_id=coalesce(pub.salida_base_id,c.salida_id) and r.es_prueba and r.estado='pagada') or c.reservados<0 or c.reservados>c.capacidad or c.disponibles<0 or c.reservados+c.disponibles>c.capacidad),'error'
 from catalogo c left join public.hila_catalogo_publicaciones_qa pub on pub.plan_id=c.salida_id
 union all select 13,'Reservas reembolsadas: devolución completa aplicada',count(*),count(*) filter(where not exists(select 1 from reembolsos f where f.reserva_id=r.id and f.tipo='total' and f.estado='confirmado' and f.aplicado_en is not null) and not ((select coalesce(sum(f.importe_centavos),0) from reembolsos f where f.reserva_id=r.id and f.tipo='parcial' and f.estado='confirmado' and f.aplicado_en is not null)=r.total_centavos and (select count(*) from public.hila_cupos_cancelados_qa k where k.reserva_id=r.id)=(select coalesce(sum(d.cantidad),0) from public.detalle_reserva d where d.reserva_id=r.id) and not exists(select 1 from public.participantes p where p.reserva_id=r.id and not p.cancelado_qa))),'error' from public.reservas r where r.es_prueba and r.estado='reembolsada'
 union all select 14,'Confirmados aún sin recuperar cupos',count(*),count(*) filter(where aplicado_en is null),'pendiente' from reembolsos where estado='confirmado'
 union all select 15,'Intentos enviados o en revisión',count(*),count(*) filter(where estado in ('solicitado','revision')),'pendiente' from reembolsos
 union all select 16,'Prevalidación y protección de RPC',1,case when to_regprocedure('public.hila_manager_reembolso_preparar_qa(uuid,text)') is null then 1 when (position('hila_sucesivo_base_qa' in pg_get_functiondef('public.hila_manager_reembolso_preparar_qa(uuid,text)'::regprocedure))=0 and position('hila_cupos_cancelados_qa' in pg_get_functiondef('public.hila_manager_reembolso_preparar_qa(uuid,text)'::regprocedure))=0) or has_function_privilege('anon','public.hila_manager_reembolso_preparar_qa(uuid,text)','EXECUTE') or has_function_privilege('authenticated','public.hila_reembolso_resultado_fin_qa(uuid,text,integer,text,text,integer)','EXECUTE') then 1 else 0 end,'error'
)
select n,control,comprobados,incidencias,
 case when incidencias>0 then case when nivel='pendiente' then 'PENDIENTE' else 'REVISAR' end when comprobados=0 then 'SIN MUESTRA' else 'OK' end resultado
from controles order by n;
