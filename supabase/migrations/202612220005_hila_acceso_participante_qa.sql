-- HILA-dev: acceso individual QA. Ejecutar una vez después de la migración 4.
-- Instalar no genera enlaces, no guarda datos personales ni abre formularios públicos.
begin;
do $$
begin
  if (select count(*) from public.salidas)<>4
    or exists(select 1 from public.salidas where venta_habilitada)
    or exists(select 1 from public.reservas where not es_prueba) then
    raise exception 'Acceso QA requiere cuatro salidas cerradas y ninguna reserva real';
  end if;
end $$;

create table public.accesos_participante_qa (
  participante_id uuid primary key references public.participantes(id),
  token_hash bytea unique not null check (octet_length(token_hash)=32),
  emitido_en timestamptz not null,
  expira_en timestamptz not null check (expira_en>emitido_en),
  consumido_en timestamptz check (consumido_en>=emitido_en)
);
alter table public.accesos_participante_qa enable row level security;
revoke all on table public.accesos_participante_qa from public,anon,authenticated,service_role;

-- Helper interno, no invocable por API. Verifica el estado persistido, no
-- sustituye la consulta a Mercado Pago ni el procesamiento de reembolsos.
create function public.hila_acceso_prueba_elegible(p_participante_id uuid)
returns boolean language sql stable security invoker set search_path = '' as $$
  select (select count(*) from public.salidas)=4
    and not exists(select 1 from public.salidas where venta_habilitada)
    and not exists(select 1 from public.reservas where not es_prueba)
    and exists (
      select 1 from public.participantes p
      join public.reservas r on r.id=p.reserva_id
      where p.id=p_participante_id and p.estado='pendiente'
        and r.es_prueba and r.estado='pagada' and r.pagada_en is not null
        and (select count(*) from public.pagos z where z.reserva_id=r.id)=1
        and exists(select 1 from public.pagos z where z.reserva_id=r.id
          and z.estado='aprobado' and z.verificado_en is not null
          and z.proveedor='mercado_pago' and z.referencia_proveedor ~ '^ORDTST[A-Z0-9]{1,64}$'
          and z.moneda=r.moneda and z.monto_centavos=r.total_centavos)
    );
$$;
revoke all on function public.hila_acceso_prueba_elegible(uuid) from public,anon,authenticated,service_role;

-- Emisión privada: solo servidor. Reemitir invalida el enlace anterior.
-- Token de 244 bits aleatorios; se almacena únicamente SHA-256.
create function public.hila_emitir_acceso_prueba(p_participante_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_token text;
  v_ahora timestamptz := clock_timestamp();
  v_expira timestamptz := v_ahora + interval '24 hours';
begin
  perform id from public.participantes where id=p_participante_id for update;
  if not public.hila_acceso_prueba_elegible(p_participante_id) then
    return jsonb_build_object('ok',false);
  end if;
  v_token:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
  insert into public.accesos_participante_qa(participante_id,token_hash,emitido_en,expira_en,consumido_en)
    values(p_participante_id,sha256(convert_to(v_token,'UTF8')),v_ahora,v_expira,null)
    on conflict(participante_id) do update set token_hash=excluded.token_hash,
      emitido_en=excluded.emitido_en,expira_en=excluded.expira_en,consumido_en=null;
  return jsonb_build_object('ok',true,'token',v_token,'expira_en',v_expira);
end $$;
revoke all on function public.hila_emitir_acceso_prueba(uuid) from public,anon,authenticated,service_role;
grant execute on function public.hila_emitir_acceso_prueba(uuid) to service_role;

-- Validación privada sin PII. No consume ni completa un formulario.
-- La futura escritura deberá repetir la validación bajo bloqueo y consumir el token
-- en la misma transacción; esta función aislada no autoriza escrituras posteriores.
create function public.hila_validar_acceso_prueba(p_token text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
  v_numero integer;
begin
  if p_token is null or length(p_token)<>64 or p_token !~ '^[0-9a-f]{64}$' then
    return jsonb_build_object('valido',false);
  end if;
  select a.participante_id,p.numero into v_id,v_numero
  from public.accesos_participante_qa a join public.participantes p on p.id=a.participante_id
  where a.token_hash=sha256(convert_to(p_token,'UTF8'))
    and a.consumido_en is null and a.expira_en>clock_timestamp()
    and public.hila_acceso_prueba_elegible(a.participante_id);
  if not found then return jsonb_build_object('valido',false); end if;
  return jsonb_build_object('valido',true,'participante_id',v_id,'numero',v_numero);
end $$;
revoke all on function public.hila_validar_acceso_prueba(text) from public,anon,authenticated,service_role;
grant execute on function public.hila_validar_acceso_prueba(text) to service_role;

do $$
declare r text; f text;
begin
  foreach r in array array['anon','authenticated','service_role'] loop
    if has_table_privilege(r,'public.accesos_participante_qa','SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') then
      raise exception 'Acceso directo a tokens no permitido';
    end if;
    foreach f in array array['public.hila_emitir_acceso_prueba(uuid)','public.hila_validar_acceso_prueba(text)'] loop
      if has_function_privilege(r,f,'EXECUTE') is distinct from (r='service_role') then
        raise exception 'Permiso inesperado en acceso individual';
      end if;
    end loop;
    if has_function_privilege(r,'public.hila_acceso_prueba_elegible(uuid)','EXECUTE') then
      raise exception 'Helper no debe estar expuesto';
    end if;
  end loop;
end $$;
commit;

select 'Acceso individual QA instalado' as resultado,
  (select count(*) from public.accesos_participante_qa) as tokens_emitidos,
  (select count(*) from public.reservas where es_prueba) as reservas_prueba,
  (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
