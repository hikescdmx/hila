-- HILA-dev exclusivamente. Ejecutar después de la migración 5.
-- El registro es una prueba de persistencia, no un endpoint de captura de datos reales.
begin;
do $$
begin
  if (select count(*) from public.salidas)<>4
    or exists(select 1 from public.salidas where venta_habilitada)
    or exists(select 1 from public.reservas where not es_prueba)
    or exists(select 1 from public.fichas_salud)
    or exists(select 1 from public.contactos_emergencia) then
    raise exception 'Instalación requiere QA sin ventas ni fichas';
  end if;
end $$;

-- Recibe solo el token. Los datos ficticios son constantes del servidor.
-- Validación y consumo son atómicos con las tres escrituras del formulario.
create function public.hila_completar_participante_prueba(p_token text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
  v_reserva uuid;
  v_numero integer;
  v_hash bytea;
  v_ahora timestamptz;
begin
  if p_token is null or length(p_token)<>64 or p_token !~ '^[0-9a-f]{64}$' then
    return jsonb_build_object('ok',false);
  end if;
  v_hash:=sha256(convert_to(p_token,'UTF8'));
  select participante_id into v_id from public.accesos_participante_qa
    where token_hash=v_hash and consumido_en is null and expira_en>clock_timestamp();
  if not found then return jsonb_build_object('ok',false); end if;
  -- Serializa con el registro QA de pagos y con reemisiones para la misma persona.
  perform pg_advisory_xact_lock(884221170044::bigint);
  perform id from public.salidas order by id for share;
  select reserva_id,numero into v_reserva,v_numero from public.participantes
    where id=v_id for update;
  if not found then return jsonb_build_object('ok',false); end if;
  perform id from public.reservas where id=v_reserva for update;
  perform id from public.pagos where reserva_id=v_reserva order by id for update;
  if not public.hila_acceso_prueba_elegible(v_id) then
    return jsonb_build_object('ok',false);
  end if;
  v_ahora:=clock_timestamp();
  -- No confiar en una validación previa. El hash puede haber sido reemplazado
  -- mientras se esperaban los bloqueos. No consumir un token vencido o usado.
  update public.accesos_participante_qa set consumido_en=v_ahora
    where participante_id=v_id and token_hash=v_hash
      and consumido_en is null and expira_en>v_ahora;
  if not found then return jsonb_build_object('ok',false); end if;

  -- Sin datos aportados por clientes. Etiquetas y evidencias solo de QA.
  update public.participantes set nombre='Aventurero QA',apellido='Prueba ficticia',
    correo='participante@example.test',celular='0000000000',mayor_de_edad=true,
    aviso_version='QA-FICTICIO-v1',aviso_aceptado_en=v_ahora,marketing=false,fotos=false,
    estado='completado',completado_en=v_ahora
    where id=v_id and estado='pendiente';
  if not found then raise exception 'Participante no disponible'; end if;
  insert into public.fichas_salud(participante_id,seguro_gastos_medicos,experiencia_previa,
    condicion_fisica,padecimientos_cirugias,alergias,estatura_cm,peso_kg,tipo_sangre,
    consentimiento_version,consentimiento_otorgado_en,consentimiento_evidencia_ref)
    values(v_id,false,'primera_vez','buena','Ficticio QA','Ficticio QA',170,65,'desconocido',
    'QA-FICTICIO-v1',v_ahora,'qa-fixture-'||v_id::text);
  insert into public.contactos_emergencia(participante_id,nombre,celular,contacto_informado)
    values(v_id,'Contacto ficticio QA','0000000001',true);
  return jsonb_build_object('ok',true,'ambiente','prueba','numero',v_numero,
    'estado','completado','token_consumido',true);
end $$;
revoke all on function public.hila_completar_participante_prueba(text) from public,anon,authenticated,service_role;
grant execute on function public.hila_completar_participante_prueba(text) to service_role;

do $$
declare r text; t text;
begin
  foreach r in array array['anon','authenticated','service_role'] loop
    if has_function_privilege(r,'public.hila_completar_participante_prueba(text)','EXECUTE') is distinct from (r='service_role') then
      raise exception 'Permiso inesperado en registro individual QA';
    end if;
    foreach t in array array['public.fichas_salud','public.contactos_emergencia','public.accesos_participante_qa'] loop
      if has_table_privilege(r,t,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') then
        raise exception 'Acceso directo a registros privados no permitido';
      end if;
    end loop;
  end loop;
end $$;
commit;
select 'Registro individual QA instalado' as resultado,
  (select count(*) from public.participantes where estado='completado') as completados,
  (select count(*) from public.fichas_salud) as fichas,
  (select count(*) from public.contactos_emergencia) as contactos,
  (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
