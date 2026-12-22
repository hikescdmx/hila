-- HILA-dev: usar las reservas QA ya verificadas. Todo cambio se revierte.
begin;
do $$
declare
  a uuid; b uuid; reserva uuid; tok text; tok2 text; tok_b text; r jsonb;
begin
  if exists(select 1 from public.accesos_participante_qa)
    or exists(select 1 from public.salidas where venta_habilitada)
    or exists(select 1 from public.reservas where not es_prueba) then
    raise exception 'QA requiere accesos vacíos y ventas cerradas';
  end if;
  select id,reserva_id into a,reserva from public.participantes
    where public.hila_acceso_prueba_elegible(id) order by id limit 1;
  select id into b from public.participantes
    where reserva_id<>reserva and public.hila_acceso_prueba_elegible(id) order by id limit 1;
  if a is null or b is null then raise exception 'Se requieren dos reservas QA pagadas'; end if;
  r:=public.hila_emitir_acceso_prueba(gen_random_uuid());
  if r->>'ok' is distinct from 'false' then raise exception 'Participante inexistente aceptado'; end if;
  tok:=public.hila_emitir_acceso_prueba(a)->>'token';
  tok_b:=public.hila_emitir_acceso_prueba(b)->>'token';
  if tok is null or tok_b is null or tok=tok_b then raise exception 'Emisión no válida'; end if;
  r:=public.hila_validar_acceso_prueba(tok);
  if r->>'valido' is distinct from 'true' or r->>'participante_id' is distinct from a::text then
    raise exception 'Acceso no asociado al participante correcto';
  end if;
  r:=public.hila_validar_acceso_prueba(tok_b);
  if r->>'participante_id' is distinct from b::text then raise exception 'Aislamiento incorrecto'; end if;
  if public.hila_validar_acceso_prueba(repeat('0',64))->>'valido' is distinct from 'false'
    or public.hila_validar_acceso_prueba('incorrecto')->>'valido' is distinct from 'false' then
    raise exception 'Token desconocido aceptado';
  end if;
  tok2:=public.hila_emitir_acceso_prueba(a)->>'token';
  if tok2 is null or tok=tok2 or public.hila_validar_acceso_prueba(tok)->>'valido' is distinct from 'false'
    or public.hila_validar_acceso_prueba(tok2)->>'valido' is distinct from 'true' then
    raise exception 'Reemisión no invalida acceso anterior';
  end if;
  update public.accesos_participante_qa set emitido_en=now()-interval '25 hours',expira_en=now()-interval '1 hour'
    where participante_id=a;
  if public.hila_validar_acceso_prueba(tok2)->>'valido' is distinct from 'false' then
    raise exception 'Token vencido aceptado';
  end if;
  update public.accesos_participante_qa set consumido_en=clock_timestamp() where participante_id=b;
  if public.hila_validar_acceso_prueba(tok_b)->>'valido' is distinct from 'false' then
    raise exception 'Token consumido aceptado';
  end if;
  tok2:=public.hila_emitir_acceso_prueba(a)->>'token';
  update public.pagos set estado='reembolsado' where reserva_id=reserva;
  if public.hila_validar_acceso_prueba(tok2)->>'valido' is distinct from 'false'
    or public.hila_emitir_acceso_prueba(a)->>'ok' is distinct from 'false' then
    raise exception 'Pago no aprobado aceptado';
  end if;
  if exists(select 1 from public.fichas_salud) or exists(select 1 from public.contactos_emergencia)
    or exists(select 1 from public.participantes where estado<>'pendiente') then
    raise exception 'QA cambió datos de participantes';
  end if;
end $$;
rollback;
select 'QA acceso individual: cambios revertidos' as resultado,
  (select count(*) from public.accesos_participante_qa) as tokens_emitidos,
  (select count(*) from public.reservas where es_prueba) as reservas_prueba,
  (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
