-- HILA PROD 007: acceso individual, registro y fichas privadas.
-- No publica formularios ni habilita ventas o registro de personas reales.
begin;
do $preflight$
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and not ventas_habilitadas)
 or exists(select 1 from public.reservas) or exists(select 1 from public.participantes)
 or exists(select 1 from public.fichas_salud) or exists(select 1 from public.contactos_emergencia)
 or to_regprocedure('public.hila_manager_asistencia_prod(uuid)') is null then
  raise exception 'Instalar 007 solo en Hila-prod despues de 006, con ventas cerradas y sin reservas';
 end if;
end $preflight$;

alter table public.hila_configuracion
 add column registro_habilitado boolean not null default false,
 add column registro_version text check(registro_version is null or char_length(btrim(registro_version)) between 1 and 80),
 add constraint hila_registro_version_activa check(not registro_habilitado or registro_version is not null);
-- El permiso administrativo general NO concede acceso automático a salud.
alter table public.hila_manager_usuarios add column fichas_autorizadas boolean not null default false;

create table public.hila_accesos_organizador (
 reserva_id uuid primary key references public.reservas(id),
 token_hash bytea not null unique check(octet_length(token_hash)=32),
 emitido_en timestamptz not null,
 expira_en timestamptz not null check(expira_en>emitido_en)
);
create table public.hila_accesos_participante (
 participante_id uuid primary key references public.participantes(id),
 token_hash bytea not null unique check(octet_length(token_hash)=32),
 emitido_en timestamptz not null,
 expira_en timestamptz not null check(expira_en>emitido_en),
 consumido_en timestamptz check(consumido_en is null or consumido_en>=emitido_en)
);
create table public.hila_fichas_auditoria (
 id bigint generated always as identity primary key,
 usuario_id uuid not null,
 participante_id uuid not null references public.participantes(id),
 accion text not null check(accion in ('consultar','exportar')),
 creado_en timestamptz not null default now()
);
alter table public.hila_accesos_organizador enable row level security;
alter table public.hila_accesos_participante enable row level security;
alter table public.hila_fichas_auditoria enable row level security;
revoke all on table public.hila_accesos_organizador,public.hila_accesos_participante,public.hila_fichas_auditoria from public,anon,authenticated,service_role;
revoke all on sequence public.hila_fichas_auditoria_id_seq from public,anon,authenticated,service_role;

create function public.hila_registro_reserva_elegible(p_reserva_id uuid)
returns boolean language sql stable security definer set search_path='' as $fn$
 select exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and registro_habilitado and registro_version is not null)
 and exists(select 1 from public.reservas r join public.hila_checkout_intentos i on i.reserva_id=r.id and i.estado='confirmado'
 join public.pagos p on p.reserva_id=r.id and p.orden_proveedor=i.orden_id
 where r.id=p_reserva_id and r.estado='pagada' and p.estado='aprobado' and p.verificado_en is not null and p.monto_centavos=r.total_centavos
 and exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.estado='activo'));
$fn$;

-- Sólo un backend privado podrá emitir o recuperar el acceso del comprador.
-- Reemitir invalida el enlace anterior. El token crudo no se persiste.
create function public.hila_emitir_acceso_organizador_prod(p_reserva_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare tok text; ahora timestamptz:=clock_timestamp(); expira timestamptz:=ahora+interval '30 days';
begin
 perform 1 from public.reservas where id=p_reserva_id for update;
 if not found or not public.hila_registro_reserva_elegible(p_reserva_id) then return jsonb_build_object('ok',false); end if;
 tok:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
 insert into public.hila_accesos_organizador(reserva_id,token_hash,emitido_en,expira_en)
 values(p_reserva_id,sha256(convert_to(tok,'UTF8')),ahora,expira)
 on conflict(reserva_id) do update set token_hash=excluded.token_hash,emitido_en=excluded.emitido_en,expira_en=excluded.expira_en;
 return jsonb_build_object('ok',true,'token',tok,'expira_en',expira);
end $fn$;

-- El organizador ve números y progreso, no fichas ni datos de salud ajenos.
create function public.hila_consultar_organizador_prod(p_token text)
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare rid uuid; personas jsonb;
begin
 if p_token is null or p_token !~ '^[a-f0-9]{64}$' then return jsonb_build_object('ok',false); end if;
 select reserva_id into rid from public.hila_accesos_organizador where token_hash=sha256(convert_to(p_token,'UTF8')) and expira_en>now();
 if rid is null or not public.hila_registro_reserva_elegible(rid) then return jsonb_build_object('ok',false); end if;
 select coalesce(jsonb_agg(jsonb_build_object('numero',p.numero,'registro_completo',p.estado='completado',
 'activo',exists(select 1 from public.hila_lugares l where l.reserva_id=rid and l.numero=p.numero and l.estado='activo')) order by p.numero),'[]'::jsonb)
 into personas from public.participantes p where p.reserva_id=rid;
 return jsonb_build_object('ok',true,'ambiente','produccion','participantes',personas);
end $fn$;

create function public.hila_emitir_invitacion_prod(p_token_organizador text,p_numero integer)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare rid uuid; pid uuid; tok text; ahora timestamptz:=clock_timestamp(); expira timestamptz:=ahora+interval '7 days';
begin
 if p_token_organizador is null or p_token_organizador !~ '^[a-f0-9]{64}$' or p_numero is null or p_numero not between 1 and 6 then return jsonb_build_object('ok',false); end if;
 select reserva_id into rid from public.hila_accesos_organizador where token_hash=sha256(convert_to(p_token_organizador,'UTF8'));
 if rid is null then return jsonb_build_object('ok',false); end if;
 perform 1 from public.reservas where id=rid for update;
 if not public.hila_registro_reserva_elegible(rid) or not exists(select 1 from public.hila_accesos_organizador a where a.reserva_id=rid
 and a.token_hash=sha256(convert_to(p_token_organizador,'UTF8')) and a.expira_en>clock_timestamp()) then return jsonb_build_object('ok',false); end if;
 select p.id into pid from public.participantes p where p.reserva_id=rid and p.numero=p_numero and p.estado='pendiente' and exists(
  select 1 from public.hila_lugares l where l.reserva_id=rid and l.numero=p.numero and l.estado='activo') for update;
 if pid is null then return jsonb_build_object('ok',false); end if;
 tok:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
 insert into public.hila_accesos_participante(participante_id,token_hash,emitido_en,expira_en)
 values(pid,sha256(convert_to(tok,'UTF8')),ahora,expira)
 on conflict(participante_id) do update set token_hash=excluded.token_hash,emitido_en=excluded.emitido_en,expira_en=excluded.expira_en,consumido_en=null;
 return jsonb_build_object('ok',true,'token',tok,'expira_en',expira,'numero',p_numero);
end $fn$;

create function public.hila_validar_invitacion_prod(p_token text)
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare n integer; version text;
begin
 if p_token is null or p_token !~ '^[a-f0-9]{64}$' then return jsonb_build_object('ok',false); end if;
 select p.numero into n from public.hila_accesos_participante a join public.participantes p on p.id=a.participante_id
 where a.token_hash=sha256(convert_to(p_token,'UTF8')) and a.consumido_en is null and a.expira_en>now()
 and p.estado='pendiente' and public.hila_registro_reserva_elegible(p.reserva_id)
 and exists(select 1 from public.hila_lugares l where l.reserva_id=p.reserva_id and l.numero=p.numero and l.estado='activo');
 if n is null then return jsonb_build_object('ok',false); end if;
 select registro_version into version from public.hila_configuracion where id;
 return jsonb_build_object('ok',true,'ambiente','produccion','numero',n,'version',version);
end $fn$;

-- Se valida el perfil y se consume la invitación dentro de una transacción.
-- Datos de salud y contacto de emergencia nunca se devuelven al organizador.
create function public.hila_completar_perfil_prod(p_token text,p_perfil jsonb)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare pid uuid; rid uuid; a public.hila_accesos_participante%rowtype; p public.participantes%rowtype; version text; ahora timestamptz:=clock_timestamp();
 campos text[]:=array['nombre','apellido','correo','celular','mayor','privacidad','salud','emergencia','marketing','fotos','seguro','experiencia','condicion','padecimientos','alergias','altura','peso','sangre','contacto_nombre','contacto_celular','version'];
 k text;
begin
 if p_token is null or p_token !~ '^[a-f0-9]{64}$' or jsonb_typeof(p_perfil) is distinct from 'object' then return jsonb_build_object('ok',false); end if;
 if (select count(*) from jsonb_object_keys(p_perfil))<>cardinality(campos) or not (p_perfil ?& campos) then return jsonb_build_object('ok',false); end if;
 foreach k in array array['nombre','apellido','correo','celular','experiencia','condicion','padecimientos','alergias','sangre','contacto_nombre','contacto_celular','version'] loop
  if jsonb_typeof(p_perfil->k) is distinct from 'string' then return jsonb_build_object('ok',false); end if;
 end loop;
 foreach k in array array['mayor','privacidad','salud','emergencia','marketing','fotos','seguro'] loop
  if jsonb_typeof(p_perfil->k) is distinct from 'boolean' then return jsonb_build_object('ok',false); end if;
 end loop;
 if p_perfil->'mayor' is distinct from 'true'::jsonb or p_perfil->'privacidad' is distinct from 'true'::jsonb
 or p_perfil->'salud' is distinct from 'true'::jsonb or p_perfil->'emergencia' is distinct from 'true'::jsonb
 or char_length(btrim(p_perfil->>'nombre')) not between 1 and 100 or char_length(btrim(p_perfil->>'apellido')) not between 1 and 100
 or char_length(btrim(p_perfil->>'correo')) not between 5 and 254 or btrim(p_perfil->>'correo') !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
 or btrim(p_perfil->>'celular') !~ '^\+?[0-9]{7,15}$'
 or btrim(p_perfil->>'contacto_celular') !~ '^\+?[0-9]{7,15}$'
 or char_length(btrim(p_perfil->>'contacto_nombre')) not between 1 and 100
 or char_length(p_perfil->>'padecimientos')>500 or char_length(p_perfil->>'alergias')>300
 or p_perfil->>'experiencia' not in ('primera_vez','alguna_vez','seguido')
 or p_perfil->>'condicion' not in ('basica','regular','buena','muy_buena')
 or p_perfil->>'sangre' not in ('O+','O-','A+','A-','B+','B-','AB+','AB-','desconocido')
 then return jsonb_build_object('ok',false); end if;
 -- Estatura y peso opcionales. Validar formato antes de convertir.
 if p_perfil->'altura' is distinct from 'null'::jsonb then
  if jsonb_typeof(p_perfil->'altura') is distinct from 'number' or p_perfil->>'altura' !~ '^[0-9]{2,3}$' then return jsonb_build_object('ok',false); end if;
  if (p_perfil->>'altura')::integer not between 50 and 250 then return jsonb_build_object('ok',false); end if;
 end if;
 if p_perfil->'peso' is distinct from 'null'::jsonb then
  if jsonb_typeof(p_perfil->'peso') is distinct from 'number' or p_perfil->>'peso' !~ '^[0-9]{1,3}(\.[0-9])?$' then return jsonb_build_object('ok',false); end if;
  if (p_perfil->>'peso')::numeric not between 20 and 350 then return jsonb_build_object('ok',false); end if;
 end if;
 select a0.participante_id,p0.reserva_id into pid,rid from public.hila_accesos_participante a0 join public.participantes p0 on p0.id=a0.participante_id
 where a0.token_hash=sha256(convert_to(p_token,'UTF8'));
 if pid is null then return jsonb_build_object('ok',false); end if;
 perform 1 from public.reservas where id=rid for update;
 select * into strict p from public.participantes where id=pid for update;
 select * into a from public.hila_accesos_participante where participante_id=pid for update;
 select registro_version into version from public.hila_configuracion where id and registro_habilitado for share;
 if not found or version is distinct from p_perfil->>'version' or not public.hila_registro_reserva_elegible(rid)
 or a.token_hash is distinct from sha256(convert_to(p_token,'UTF8')) or a.consumido_en is not null or a.expira_en<=clock_timestamp()
 or p.estado<>'pendiente' or not exists(select 1 from public.hila_lugares l where l.reserva_id=rid and l.numero=p.numero and l.estado='activo') then
  return jsonb_build_object('ok',false);
 end if;
 update public.participantes set nombre=btrim(p_perfil->>'nombre'),apellido=btrim(p_perfil->>'apellido'),
 correo=lower(btrim(p_perfil->>'correo')),celular=btrim(p_perfil->>'celular'),mayor_de_edad=true,
 aviso_version=version,aviso_aceptado_en=ahora,marketing=(p_perfil->>'marketing')::boolean,fotos=(p_perfil->>'fotos')::boolean,
 estado='completado',completado_en=ahora where id=pid;
 insert into public.fichas_salud(participante_id,seguro_gastos_medicos,experiencia_previa,condicion_fisica,padecimientos_cirugias,alergias,estatura_cm,peso_kg,tipo_sangre,consentimiento_version,consentimiento_otorgado_en,consentimiento_evidencia_ref)
 values(pid,(p_perfil->>'seguro')::boolean,p_perfil->>'experiencia',p_perfil->>'condicion',p_perfil->>'padecimientos',p_perfil->>'alergias',
 (p_perfil->>'altura')::smallint,(p_perfil->>'peso')::numeric,p_perfil->>'sangre',version,ahora,'registro-individual:'||pid::text);
 insert into public.contactos_emergencia(participante_id,nombre,celular,contacto_informado)
 values(pid,btrim(p_perfil->>'contacto_nombre'),btrim(p_perfil->>'contacto_celular'),true);
 update public.hila_accesos_participante set consumido_en=ahora where participante_id=pid;
 return jsonb_build_object('ok',true,'ambiente','produccion','registro_completo',true);
end $fn$;

-- Acceso mínimo a fichas para operadores expresamente autorizados.
create function public.hila_manager_ficha_prod(p_participante_id uuid,p_accion text)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare u uuid; ficha jsonb;
begin
 u:=public.hila_manager_autorizar();
 if not exists(select 1 from public.hila_manager_usuarios where usuario_id=u and activo and fichas_autorizadas) then return jsonb_build_object('ok',false,'error','Acceso a ficha no autorizado.'); end if;
 if p_accion is null or p_accion not in ('consultar','exportar') then return jsonb_build_object('ok',false,'error','Accion invalida.'); end if;
 select jsonb_build_object('numero',p.numero,'nombre',p.nombre,'apellido',p.apellido,'correo',p.correo,'celular',p.celular,'mayor_de_edad',p.mayor_de_edad,'marketing',p.marketing,'fotos',p.fotos,'completado_en',p.completado_en,
 'seguro_gastos_medicos',f.seguro_gastos_medicos,'experiencia_previa',f.experiencia_previa,'condicion_fisica',f.condicion_fisica,'padecimientos_cirugias',f.padecimientos_cirugias,'alergias',f.alergias,'estatura_cm',f.estatura_cm,'peso_kg',f.peso_kg,'tipo_sangre',f.tipo_sangre,
 'contacto_emergencia',c.nombre,'telefono_emergencia',c.celular,'contacto_informado',c.contacto_informado,'aviso_version',p.aviso_version,'aviso_aceptado_en',p.aviso_aceptado_en,'consentimiento_version',f.consentimiento_version,'consentimiento_otorgado_en',f.consentimiento_otorgado_en)
 into ficha from public.participantes p join public.reservas r on r.id=p.reserva_id join public.fichas_salud f on f.participante_id=p.id and f.consentimiento_revocado_en is null
 join public.contactos_emergencia c on c.participante_id=p.id
 where p.id=p_participante_id and p.estado='completado' and r.estado='pagada' and exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo');
 if ficha is null then return jsonb_build_object('ok',false,'error','Ficha no disponible.'); end if;
 insert into public.hila_fichas_auditoria(usuario_id,participante_id,accion) values(u,p_participante_id,p_accion);
 return jsonb_build_object('ok',true,'ambiente','produccion','ficha',ficha);
end $fn$;

revoke all on function public.hila_registro_reserva_elegible(uuid),public.hila_emitir_acceso_organizador_prod(uuid),public.hila_consultar_organizador_prod(text),public.hila_emitir_invitacion_prod(text,integer),public.hila_validar_invitacion_prod(text),public.hila_completar_perfil_prod(text,jsonb),public.hila_manager_ficha_prod(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.hila_emitir_acceso_organizador_prod(uuid),public.hila_consultar_organizador_prod(text),public.hila_emitir_invitacion_prod(text,integer),public.hila_validar_invitacion_prod(text),public.hila_completar_perfil_prod(text,jsonb) to service_role;
grant execute on function public.hila_manager_ficha_prod(uuid,text) to authenticated;

do $regresion$
declare fn text; u uuid; v uuid; fecha date; i uuid:=gen_random_uuid(); rid uuid; pid uuid; pid2 uuid; ref text; o text; pay text; x jsonb; org text; tok text; old text; marca text;
 perfil jsonb:='{"nombre":"Persona ficticia","apellido":"Regresion","correo":"test@example.invalid","celular":"0000000000","mayor":true,"privacidad":true,"salud":true,"emergencia":true,"marketing":false,"fotos":false,"seguro":false,"experiencia":"primera_vez","condicion":"regular","padecimientos":"","alergias":"","altura":null,"peso":null,"sangre":"desconocido","contacto_nombre":"Contacto ficticio","contacto_celular":"0000000001","version":"REGRESION-007"}'::jsonb;
begin
 foreach fn in array array['public.hila_emitir_acceso_organizador_prod(uuid)','public.hila_consultar_organizador_prod(text)','public.hila_emitir_invitacion_prod(text,integer)','public.hila_validar_invitacion_prod(text)','public.hila_completar_perfil_prod(text,jsonb)'] loop
  if has_function_privilege('anon',fn,'EXECUTE') or has_function_privilege('authenticated',fn,'EXECUTE') or not has_function_privilege('service_role',fn,'EXECUTE') then raise exception 'Permisos inesperados'; end if;
 end loop;
 if has_table_privilege('service_role','public.fichas_salud','SELECT,INSERT,UPDATE,DELETE')
 or has_table_privilege('authenticated','public.hila_fichas_auditoria','SELECT,INSERT,UPDATE,DELETE')
 or has_function_privilege('anon','public.hila_manager_ficha_prod(uuid,text)','EXECUTE') then raise exception 'Acceso privado inesperado'; end if;
 begin
  select usuario_id into u from public.hila_manager_usuarios where activo limit 1;
  if u is null then raise exception 'Sin operador activo'; end if;
  perform set_config('request.jwt.claim.sub',u::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
  select d::date into fecha from generate_series(((clock_timestamp() at time zone 'America/Mexico_City')::date+365)::timestamp,((clock_timestamp() at time zone 'America/Mexico_City')::date+730)::timestamp,interval '1 day') d
   where not exists(select 1 from public.salidas s where s.experiencia_id='vf' and s.fecha_salida=d::date) order by d limit 1;
  if fecha is null then raise exception 'Sin fecha para regresion'; end if;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,capacidad,precio_centavos,estado_publicacion,venta_habilitada)
   values('vf',fecha,fecha,2,580000,'abierta',true) returning id into v;
  update public.hila_configuracion set ventas_habilitadas=true where id;
  x:=public.hila_preparar_checkout_prod(i,array[v],2,'Comprador ficticio','test@example.invalid',1160000);
  if x->>'ok' is distinct from 'true' then raise exception 'No se preparó apartado'; end if;
  rid:=(x->>'reserva_id')::uuid;ref:=x->>'referencia_externa';o:='ORDREG'||upper(replace(i::text,'-',''));pay:='PAYREG'||upper(replace(i::text,'-',''));
  x:=public.hila_asociar_orden_prod(i,o,ref,1160000);if x->>'ok' is distinct from 'true' then raise exception 'Vínculo falló'; end if;
  x:=public.hila_confirmar_pago_prod(i,o,pay,ref,1160000,1160000,1,true);if x->>'ok' is distinct from 'true' then raise exception 'Pago falló'; end if;
  x:=public.hila_emitir_acceso_organizador_prod(rid);if x->>'ok' is distinct from 'false' then raise exception 'Registro cerrado no bloqueado'; end if;
  update public.hila_configuracion set registro_habilitado=true,registro_version='REGRESION-007' where id;
  org:=public.hila_emitir_acceso_organizador_prod(rid)->>'token';if org is null then raise exception 'No se emitió acceso'; end if;
  x:=public.hila_consultar_organizador_prod(org);if jsonb_array_length(x->'participantes')<>2 then raise exception 'Organizador incorrecto'; end if;
  old:=public.hila_emitir_invitacion_prod(org,1)->>'token';
  tok:=public.hila_emitir_invitacion_prod(org,1)->>'token';
  if tok is null or old is null or old=tok or public.hila_validar_invitacion_prod(old)->>'ok' is distinct from 'false' then raise exception 'No se revocó enlace anterior'; end if;
  x:=public.hila_completar_perfil_prod(tok,perfil||'{"salud":false}'::jsonb);if x->>'ok' is distinct from 'false' then raise exception 'Aceptó sin consentimiento'; end if;
  x:=public.hila_completar_perfil_prod(tok,perfil);if x->>'ok' is distinct from 'true' then raise exception 'Registro no aplicado'; end if;
  x:=public.hila_completar_perfil_prod(tok,perfil);if x->>'ok' is distinct from 'false' then raise exception 'Token reutilizado'; end if;
  select id into pid from public.participantes where reserva_id=rid and numero=1;
  select id into pid2 from public.participantes where reserva_id=rid and numero=2;
  if not exists(select 1 from public.participantes where id=pid and estado='completado') or not exists(select 1 from public.fichas_salud where participante_id=pid)
  or not exists(select 1 from public.contactos_emergencia where participante_id=pid) or not exists(select 1 from public.participantes where id=pid2 and estado='pendiente')
  or exists(select 1 from public.fichas_salud where participante_id=pid2) then raise exception 'Aislamiento de participante incorrecto'; end if;
  x:=public.hila_manager_ficha_prod(pid,'consultar');if x->>'ok' is distinct from 'false' then raise exception 'Ficha sin permiso'; end if;
  update public.hila_manager_usuarios set fichas_autorizadas=true where usuario_id=u;
  x:=public.hila_manager_ficha_prod(pid,'consultar');if x->>'ok' is distinct from 'true' or not exists(select 1 from public.hila_fichas_auditoria where participante_id=pid and usuario_id=u) then raise exception 'Ficha o auditoría incorrecta'; end if;
  raise exception using errcode='PZ007',message='ROLLBACK_REGRESION_007';
 exception when sqlstate 'PZ007' then
  get stacked diagnostics marca=message_text;
  if marca<>'ROLLBACK_REGRESION_007' then raise; end if;
 end;
 if exists(select 1 from public.hila_configuracion where ventas_habilitadas or registro_habilitado)
 or exists(select 1 from public.hila_manager_usuarios where fichas_autorizadas)
 or exists(select 1 from public.reservas) or exists(select 1 from public.participantes) or exists(select 1 from public.fichas_salud)
 or exists(select 1 from public.hila_accesos_participante) or exists(select 1 from public.hila_accesos_organizador)
 or exists(select 1 from public.hila_fichas_auditoria) then raise exception 'Regresion no revertida'; end if;
end $regresion$;
commit;
select 'HILA PROD: registro privado instalado; regresion OK' as resultado,
 (select ventas_habilitadas from public.hila_configuracion where id) as ventas_habilitadas,
 (select registro_habilitado from public.hila_configuracion where id) as registro_habilitado,
 (select count(*) from public.participantes) as participantes,
 (select count(*) from public.fichas_salud) as fichas,
 (select count(*) from public.hila_accesos_participante) as invitaciones;
