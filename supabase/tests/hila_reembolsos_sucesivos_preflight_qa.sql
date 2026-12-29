-- Read-only QA preflight. No payment calls, no writes, no participant names.
-- The current live implementation supports only the first refund: do not remove that guard.
with compras as (
  select r.id,r.estado,r.total_centavos,
    (select count(*) from public.detalle_reserva d where d.reserva_id=r.id) * r.cantidad as lugares_originales,
    (select count(*) from public.hila_cupos_cancelados_qa k where k.reserva_id=r.id) as lugares_cancelados,
    (select count(*) from public.participantes p where p.reserva_id=r.id and not p.cancelado_qa) as participantes_activos
  from public.reservas r where r.es_prueba
), previos as (
  select f.reserva_id,count(*) as devoluciones,
    sum(f.importe_centavos) as devolucion_hila_centavos,
    sum(f.lugares_liberados) as lugares_liberados,
    bool_and(f.estado='confirmado' and f.referencia_reembolso is not null
      and f.confirmado_en is not null and f.aplicado_en is not null
      and f.reembolso_mp_centavos is not distinct from f.importe_centavos
      and c.reserva_id is not distinct from f.reserva_id
      and f.importe_centavos is not distinct from (c.estimacion->>'total_estimado_centavos')::integer
      and f.precio_reserva_centavos is not distinct from r.total_centavos
      and f.lugares_liberados is not distinct from (select count(*)::integer from public.hila_cupos_cancelados_qa k where k.solicitud_id=f.solicitud_id)) as historial_conciliado
  from public.hila_reembolsos_qa f
  join public.reservas r on r.id=f.reserva_id
  left join public.hila_cancelaciones_qa c on c.id=f.solicitud_id
  where r.es_prueba and f.tipo='parcial'
  group by f.reserva_id
), candidatos as (
  select left(r.id::text,8) as reserva_qa,
    round(r.total_centavos::numeric/100,2) as precio_original,
    round(p.devolucion_hila_centavos::numeric/100,2) as devuelto,
    round((r.total_centavos-p.devolucion_hila_centavos)::numeric/100,2) as saldo_hila,
    r.lugares_originales-r.lugares_cancelados as lugares_activos,
    r.participantes_activos,
    p.historial_conciliado is true and p.lugares_liberados=r.lugares_cancelados
      and p.devolucion_hila_centavos>0 and p.devolucion_hila_centavos<r.total_centavos
      and r.lugares_cancelados>0 and r.lugares_cancelados<r.lugares_originales
      and r.estado='pagada' as conciliado
  from compras r join previos p on p.reserva_id=r.id
)
select (select count(*) from public.salidas where venta_habilitada) as ventas_reales_habilitadas,
       (select count(*) from public.reservas where not es_prueba) as reservas_reales,
       count(*) filter(where conciliado) as reservas_parciales_conciliadas,
       count(*) filter(where conciliado is not true) as casos_a_revisar,
       coalesce(jsonb_agg(to_jsonb(c) order by reserva_qa),'[]'::jsonb) as detalle_qa
from candidatos c;
