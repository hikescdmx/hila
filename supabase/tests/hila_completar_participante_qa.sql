-- Solo Hila-dev. Usa dos reservas QA existentes; todas las escrituras se revierten.
begin;
do $$
declare
  a uuid; b uuid; rb uuid; tok text; old text; tb text; r jsonb;
  conflicto boolean := false;
begin
  if exists(select 1 from public.accesos_participante_qa)
    or exists(select 1 from public.fichas_salud)
    or exists(select 1 from public.contactos_emergencia)
    or exists(select 1 from public.participantes where estado<>'pendiente')
    or exists(select 1 from public.salidas where venta_habilitada)
    or exists(select 1 from public.reservas where not es_prueba) then
    raise exception 'QA requiere formularios y accesos vacíos';
  end if;
  select id into a from public.participantes where public.hila_acceso_prueba_elegible(id) order by id limit 1;
  select id,reserva_id into b,rb from public.participantes
    where id<>a and reserva_id<>(select reserva_id from public.participantes where id=a)
      and public.hila_acceso_prueba_elegible(id) order by id limit 1;
  if a is null or b is null then raise exception 'Se requieren dos reservas QA'; end if;
  old:=public.hila_emitir_acceso_prueba(a)->>'token';
  tok:=public.hila_emitir_acceso_prueba(a)->>'token';
  tb:=public.hila_emitir_acceso_prueba(b)->>'token';
  if tok is null or tb is null or old is null then raise exception 'Emisión fallida'; end if;
  if public.hila_completar_participante_prueba(old)->>'ok' is distinct from 'false'
    or public.hila_completar_participante_prueba('invalido')->>'ok' is distinct from 'false' then
    raise exception 'Token inválido aceptado';
  end if;
  update public.pagos set estado='reembolsado' where reserva_id=rb;
  if public.hila_completar_participante_prueba(tb)->>'ok' is distinct from 'false' then
    raise exception 'Pago no aprobado aceptado';
  end if;
  update public.pagos set estado='aprobado' where reserva_id=rb;
  update public.accesos_participante_qa set emitido_en=now()-interval '25 hours',expira_en=now()-interval '1 hour'
    where participante_id=b;
  if public.hila_completar_participante_prueba(tb)->>'ok' is distinct from 'false' then
    raise exception 'Token vencido aceptado';
  end if;
  tb:=public.hila_emitir_acceso_prueba(b)->>'token';
  -- Forzar un fallo de escritura: el token y estado del participante deben
  -- quedar intactos si falla el último insert de la operación.
  insert into public.contactos_emergencia(participante_id,nombre,celular,contacto_informado)
    values(b,'Conflicto ficticio','0000000001',true);
  begin
    perform public.hila_completar_participante_prueba(tb);
  exception when unique_violation then conflicto:=true;
  end;
  if not conflicto or public.hila_validar_acceso_prueba(tb)->>'valido' is distinct from 'true'
    or (select estado from public.participantes where id=b) is distinct from 'pendiente'
    or exists(select 1 from public.fichas_salud where participante_id=b)
    or exists(select 1 from public.accesos_participante_qa where participante_id=b and consumido_en is not null) then
    raise exception 'La escritura no fue atómica';
  end if;
  delete from public.contactos_emergencia where participante_id=b;
  r:=public.hila_completar_participante_prueba(tok);
  if r->>'ok' is distinct from 'true' or r->>'estado' is distinct from 'completado'
    or r->>'token_consumido' is distinct from 'true' then raise exception 'Registro no completado'; end if;
  if public.hila_completar_participante_prueba(tok)->>'ok' is distinct from 'false'
    or public.hila_validar_acceso_prueba(tok)->>'valido' is distinct from 'false'
    or public.hila_emitir_acceso_prueba(a)->>'ok' is distinct from 'false' then
    raise exception 'Acceso reutilizado';
  end if;
  if not exists(select 1 from public.participantes where id=a and estado='completado'
        and correo='participante@example.test' and aviso_version='QA-FICTICIO-v1')
    or not exists(select 1 from public.fichas_salud where participante_id=a and tipo_sangre='desconocido')
    or not exists(select 1 from public.contactos_emergencia where participante_id=a and nombre='Contacto ficticio QA')
    or not exists(select 1 from public.accesos_participante_qa where participante_id=a and consumido_en is not null)
    or (select estado from public.participantes where id=b) is distinct from 'pendiente'
    or (select count(*) from public.fichas_salud)<>1
    or (select count(*) from public.contactos_emergencia)<>1
    or public.hila_validar_acceso_prueba(tb)->>'valido' is distinct from 'true' then
    raise exception 'Datos incorrectos o aislamiento de participante roto';
  end if;
end $$;
rollback;
select 'QA registro individual: cambios revertidos' as resultado,
  (select count(*) from public.participantes where estado='completado') as completados,
  (select count(*) from public.fichas_salud) as fichas,
  (select count(*) from public.contactos_emergencia) as contactos,
  (select count(*) from public.accesos_participante_qa) as tokens_emitidos,
  (select count(*) from public.reservas where es_prueba) as reservas_prueba,
  (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
