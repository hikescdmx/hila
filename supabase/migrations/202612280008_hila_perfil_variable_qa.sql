-- HILA-dev: persistencia de perfiles variables, EXCLUSIVAMENTE sintéticos.
-- No cambia reservas existentes, no habilita ventas, no acepta texto personal.
-- La prueba incluida usa una reserva temporal, sin contactar Mercado Pago, y se revierte.
begin;

do $$
begin
  perform public.hila_checkout_qa_bloquear();
  if (select count(*) from public.salidas) <> 4
    or exists(select 1 from public.salidas where venta_habilitada)
    or exists(select 1 from public.reservas where not es_prueba) then
    raise exception 'Instalación permitida únicamente en HILA-dev sin ventas reales';
  end if;
end $$;

create or replace function public.hila_completar_perfil_prueba(p_token text,p_perfil jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_id uuid;
  v_reserva uuid;
  v_valid jsonb;
  v_result jsonb;
  v_modelo text;
begin
  -- Solo valores de catálogo QA; rechazar campos extra, nulos, tipos incorrectos y texto libre.
  if p_token is null or p_token !~ '^[a-f0-9]{64}$'
    or jsonb_typeof(p_perfil) is distinct from 'object' then
    return jsonb_build_object('ok',false);
  end if;
  if (select count(*) from jsonb_object_keys(p_perfil)) <> 16
    or not (p_perfil ?& array['perfil','seguro','experiencia','condicion','altura','peso','sangre',
        'padecimientos','alergias','mayor','privacidad','salud','emergencia','ack','marketing','fotos'])
    or p_perfil->'perfil' not in ('"aventurero_qa"'::jsonb,'"explorador_qa"'::jsonb)
    or jsonb_typeof(p_perfil->'seguro') is distinct from 'boolean'
    or p_perfil->'experiencia' not in ('"primera_vez"'::jsonb,'"alguna_vez"'::jsonb,'"seguido"'::jsonb)
    or p_perfil->'condicion' not in ('"basica"'::jsonb,'"regular"'::jsonb,'"buena"'::jsonb,'"muy_buena"'::jsonb)
    or p_perfil->'altura' not in ('160'::jsonb,'170'::jsonb,'180'::jsonb)
    or p_perfil->'peso' not in ('55'::jsonb,'65'::jsonb,'75'::jsonb)
    or p_perfil->'sangre' not in ('"O+"'::jsonb,'"O-"'::jsonb,'"A+"'::jsonb,'"A-"'::jsonb,'"B+"'::jsonb,'"B-"'::jsonb,'"AB+"'::jsonb,'"AB-"'::jsonb,'"desconocido"'::jsonb)
    or p_perfil->'padecimientos' not in ('"ninguno"'::jsonb,'"ejemplo_qa"'::jsonb)
    or p_perfil->'alergias' not in ('"ninguna"'::jsonb,'"ejemplo_qa"'::jsonb)
    or p_perfil->'mayor' is distinct from 'true'::jsonb
    or p_perfil->'privacidad' is distinct from 'true'::jsonb
    or p_perfil->'salud' is distinct from 'true'::jsonb
    or p_perfil->'emergencia' is distinct from 'true'::jsonb
    or p_perfil->'ack' is distinct from 'true'::jsonb
    or jsonb_typeof(p_perfil->'marketing') is distinct from 'boolean'
    or jsonb_typeof(p_perfil->'fotos') is distinct from 'boolean' then
    return jsonb_build_object('ok',false);
  end if;
  -- Usa los controles y bloqueos de QA ya existentes.
  perform public.hila_checkout_qa_bloquear();
  v_valid:=public.hila_validar_acceso_prueba(p_token);
  if v_valid->>'valido' is distinct from 'true' then
    return jsonb_build_object('ok',false);
  end if;
  v_id:=(v_valid->>'participante_id')::uuid;
  select reserva_id into v_reserva from public.participantes where id=v_id;
  if not exists(select 1 from public.intentos_checkout_qa where id=v_reserva and confirmado_en is not null) then
    return jsonb_build_object('ok',false);
  end if;

  -- La función anterior consume el token y crea las tres filas en la misma transacción.
  -- Si cualquier actualización posterior falla, el consumo y las tres escrituras se revierten.
  v_result:=public.hila_completar_participante_prueba(p_token);
  if v_result->>'ok' is distinct from 'true' then
    return jsonb_build_object('ok',false);
  end if;
  v_modelo:=p_perfil->>'perfil';
  update public.participantes set
    nombre=case v_modelo when 'explorador_qa' then 'Explorador QA' else 'Aventurero QA' end,
    apellido='Prueba ficticia',
    correo=case v_modelo when 'explorador_qa' then 'explorador@example.test' else 'participante@example.test' end,
    celular=case v_modelo when 'explorador_qa' then '0000000002' else '0000000000' end,
    aviso_version='QA-FICTICIO-v2',
    marketing=(p_perfil->>'marketing')::boolean,
    fotos=(p_perfil->>'fotos')::boolean
    where id=v_id and estado='completado';
  if not found then raise exception 'Participante QA ausente'; end if;
  update public.fichas_salud set
    seguro_gastos_medicos=(p_perfil->>'seguro')::boolean,
    experiencia_previa=p_perfil->>'experiencia',
    condicion_fisica=p_perfil->>'condicion',
    estatura_cm=(p_perfil->>'altura')::smallint,
    peso_kg=(p_perfil->>'peso')::numeric,
    tipo_sangre=p_perfil->>'sangre',
    padecimientos_cirugias=case p_perfil->>'padecimientos' when 'ninguno' then 'Ninguno (ficticio QA)' else 'Ejemplo de padecimiento ficticio QA' end,
    alergias=case p_perfil->>'alergias' when 'ninguna' then 'Ninguna (ficticia QA)' else 'Ejemplo de alergia ficticia QA' end,
    consentimiento_version='QA-FICTICIO-v2'
    where participante_id=v_id;
  if not found then raise exception 'Ficha QA ausente'; end if;
  update public.contactos_emergencia set
    nombre=case v_modelo when 'explorador_qa' then 'Contacto ficticio QA 2' else 'Contacto ficticio QA' end,
    celular=case v_modelo when 'explorador_qa' then '0000000003' else '0000000001' end
    where participante_id=v_id;
  if not found then raise exception 'Contacto QA ausente'; end if;
  return v_result||jsonb_build_object('perfil_qa_guardado',true);
end $$;

revoke all on function public.hila_completar_perfil_prueba(text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.hila_completar_perfil_prueba(text,jsonb) to service_role;

-- Prueba integrada: reserva y dos lugares sintéticos, con rollback de todas las filas
-- mediante subtransacción. No se modifica ninguna reserva anterior.
do $$
declare
  id_test uuid:=gen_random_uuid();
  salida uuid;
  orden text:='ORDTSTQA'||upper(replace(gen_random_uuid()::text,'-',''));
  v_quote jsonb; monto integer; p1 uuid; p2 uuid; tok text; result jsonb;
  perfil jsonb:='{"perfil":"explorador_qa","seguro":true,"experiencia":"alguna_vez","condicion":"regular","altura":180,"peso":75,"sangre":"A+","padecimientos":"ninguno","alergias":"ejemplo_qa","mayor":true,"privacidad":true,"salud":true,"emergencia":true,"ack":true,"marketing":false,"fotos":true}'::jsonb;
  role_name text;
  revierte boolean:=false;
begin
  foreach role_name in array array['anon','authenticated','service_role'] loop
    if has_function_privilege(role_name,'public.hila_completar_perfil_prueba(text,jsonb)','EXECUTE') is distinct from (role_name='service_role') then
      raise exception 'Permiso inesperado en registro QA';
    end if;
  end loop;
  if has_table_privilege('service_role','public.fichas_salud','SELECT,INSERT,UPDATE,DELETE')
    or has_table_privilege('service_role','public.contactos_emergencia','SELECT,INSERT,UPDATE,DELETE') then
    raise exception 'No debe existir acceso directo a datos privados';
  end if;
  begin
    select id into salida from public.salidas order by id limit 1;
    v_quote:=public.hila_preparar_checkout_prueba(id_test,array[salida],2);
    monto:=(v_quote->'cotizacion'->>'total_centavos')::integer;
    perform public.hila_vincular_checkout_prueba(id_test,orden,monto);
    perform public.hila_confirmar_checkout_prueba(id_test,orden,monto);
    select id into p1 from public.participantes where reserva_id=id_test and numero=1;
    select id into p2 from public.participantes where reserva_id=id_test and numero=2;
    tok:=public.hila_emitir_acceso_prueba(p1)->>'token';
    if tok is null or p1 is null or p2 is null then raise exception 'Fixture QA no disponible'; end if;

    if public.hila_completar_perfil_prueba(tok,perfil||'{"nombre":"texto libre"}'::jsonb)->>'ok' is distinct from 'false'
       or public.hila_completar_perfil_prueba(tok,perfil||'{"salud":false}'::jsonb)->>'ok' is distinct from 'false'
       or public.hila_completar_perfil_prueba(tok,perfil||'{"altura":null}'::jsonb)->>'ok' is distinct from 'false'
       or public.hila_validar_acceso_prueba(tok)->>'valido' is distinct from 'true' then
      raise exception 'Validación de perfil QA fallida';
    end if;
    result:=public.hila_completar_perfil_prueba(tok,perfil);
    if result->>'perfil_qa_guardado' is distinct from 'true'
       or public.hila_completar_perfil_prueba(tok,perfil)->>'ok' is distinct from 'false'
       or not exists(select 1 from public.participantes where id=p1 and estado='completado' and nombre='Explorador QA' and correo='explorador@example.test' and fotos and not marketing)
       or not exists(select 1 from public.fichas_salud where participante_id=p1 and estatura_cm=180 and peso_kg=75 and tipo_sangre='A+' and seguro_gastos_medicos and experiencia_previa='alguna_vez')
       or not exists(select 1 from public.contactos_emergencia where participante_id=p1 and celular='0000000003')
       or not exists(select 1 from public.participantes where id=p2 and estado='pendiente')
       or exists(select 1 from public.fichas_salud where participante_id=p2) then
      raise exception 'Persistencia o aislamiento QA fallido';
    end if;
    raise exception using errcode='Z0001',message='Rollback del fixture QA';
  exception when sqlstate 'Z0001' then
    revierte:=true;
  end;
  if not revierte or exists(select 1 from public.reservas where id=id_test)
    or exists(select 1 from public.intentos_checkout_qa where id=id_test)
    or exists(select 1 from public.pagos where referencia_proveedor=orden) then
    raise exception 'La prueba no se revirtió';
  end if;
end $$;

commit;
select 'Perfil QA instalado; prueba integrada revertida' as resultado,
  (select count(*) from public.participantes where estado='completado') as completados,
  (select count(*) from public.fichas_salud) as fichas,
  (select count(*) from public.contactos_emergencia) as contactos,
  (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
