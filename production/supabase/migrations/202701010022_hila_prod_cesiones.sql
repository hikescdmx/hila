-- HILA prod 022: cesión por posición comercial, sin tocar pagos/cupos.
begin;
set local lock_timeout='5s';
set local statement_timeout='90s';
do $check$ begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion')
 or to_regprocedure('public.hila_saldo_codigo_restituido_interno_prod(uuid,text)') is null then
  raise exception 'Instalar solo en Hila-prod con 021';
 end if;
end $check$;
alter table public.hila_configuracion add column cesiones_habilitadas boolean not null default false;
alter table public.salidas add column hora_salida time without time zone;
create table public.hila_cesiones_prod(
 id uuid primary key default gen_random_uuid(),
 reserva_id uuid not null, salida_id uuid not null, numero integer not null,
 operador_id uuid not null,
 aviso_en timestamptz not null,
 inicio_en timestamptz not null,
 creado_en timestamptz not null default clock_timestamp(),
 token_hash bytea not null unique check(octet_length(token_hash)=32),
 token_emitido_en timestamptz not null,
 expira_en timestamptz not null,
 completado_en timestamptz,
 consentimiento_revocado_en timestamptz,
 revocado_en timestamptz,
 perfil jsonb,
 foreign key(reserva_id,salida_id,numero) references public.hila_lugares(reserva_id,salida_id,numero),
 check(aviso_en<=inicio_en-interval '48 hours' and aviso_en<=creado_en),
 check(expira_en>token_emitido_en and expira_en<=inicio_en),
 check((perfil is null)=(completado_en is null)),
 check(consentimiento_revocado_en is null or (completado_en is not null and consentimiento_revocado_en>=completado_en)),
 check(perfil is null or jsonb_typeof(perfil)='object')
);
create unique index hila_cesion_posicion_actual on public.hila_cesiones_prod(reserva_id,salida_id,numero) where revocado_en is null;
create table public.hila_cesion_ficha_auditoria_prod(
 id uuid primary key default gen_random_uuid(), cesion_id uuid not null references public.hila_cesiones_prod(id),
 usuario_id uuid not null, accion text not null check(accion in ('consultar','exportar')),
 creado_en timestamptz not null default clock_timestamp()
);
alter table public.hila_cesiones_prod enable row level security;
alter table public.hila_cesion_ficha_auditoria_prod enable row level security;
revoke all on public.hila_cesiones_prod,public.hila_cesion_ficha_auditoria_prod from public,anon,authenticated,service_role;
-- La asignación original deja de representar exclusivamente el lugar cedido.
create function public.hila_lugar_original_activo_prod(p_reserva uuid,p_numero integer)
returns boolean language sql stable set search_path='' as $fn$
 select exists(select 1 from public.hila_lugares l where l.reserva_id=p_reserva and l.numero=p_numero and l.estado='activo'
 and not exists(select 1 from public.hila_cesiones_prod c where (c.reserva_id,c.salida_id,c.numero)=(l.reserva_id,l.salida_id,l.numero) and c.revocado_en is null));
$fn$;
create function public.hila_cesion_activa_interno_prod(p_id uuid)
returns boolean language sql stable set search_path='' as $fn$
 select exists(select 1 from public.hila_cesiones_prod c join public.hila_lugares l
 on (l.reserva_id,l.salida_id,l.numero)=(c.reserva_id,c.salida_id,c.numero)
 join public.reservas r on r.id=c.reserva_id and r.estado='pagada'
 where c.id=p_id and c.revocado_en is null and l.estado='activo');
$fn$;
-- Vista privada para listas/reportes: el número comercial no cambia, pero la persona sí.
create view public.hila_asistencia_personas_prod as
 select l.reserva_id,l.salida_id,l.numero,
 coalesce(c.id,p.id) as id,
 case when c.id is null then p.estado when c.completado_en is null then 'pendiente' else 'completado' end as estado,
 case when c.id is null then p.nombre else c.perfil->>'nombre' end as nombre,
 case when c.id is null then p.apellido else c.perfil->>'apellido' end as apellido,
 c.id is not null as cedido
 from public.hila_lugares l join public.participantes p on p.reserva_id=l.reserva_id and p.numero=l.numero
 left join public.hila_cesiones_prod c on (c.reserva_id,c.salida_id,c.numero)=(l.reserva_id,l.salida_id,l.numero) and c.revocado_en is null
 where l.estado='activo';
revoke all on public.hila_asistencia_personas_prod from public,anon,authenticated,service_role;

-- Operadores autorizados gestionan un solo lugar. El enlace es personal y privado.
-- Acción crear: aviso recibido no más tarde de inicio-48h; registrar hora real si falta.
-- Acción renovar: sólo una cesión pendiente ya autorizada, sin reiniciar el plazo.
create function public.hila_manager_cesion_prod(p_reserva_id uuid,p_salida_id uuid,p_numero integer,p_hora time,p_aviso timestamp,p_operacion text)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare u uuid; r public.reservas%rowtype; s public.salidas%rowtype; c public.hila_cesiones_prod%rowtype; tok text; ahora timestamptz; aviso timestamptz; inicio timestamptz; fin timestamptz; nuevo uuid;
begin
 u:=public.hila_manager_autorizar();
 if not exists(select 1 from public.hila_manager_usuarios where usuario_id=u and activo and reembolsos_autorizados)
 or not exists(select 1 from public.hila_configuracion where id and cesiones_habilitadas and registro_habilitado) then
  return jsonb_build_object('ok',false,'error','Cesiones no habilitadas o no autorizadas.');
 end if;
 if p_operacion is null or p_operacion not in ('crear','renovar') or p_numero is null or p_numero not between 1 and 6 then
  return jsonb_build_object('ok',false,'error','Selección inválida.'); end if;
 select * into r from public.reservas where id=p_reserva_id and estado='pagada' for update;
 if not found or not public.hila_registro_reserva_elegible(p_reserva_id) then return jsonb_build_object('ok',false,'error','Reserva no disponible.'); end if;
 if exists(select 1 from public.hila_cancelaciones_prod where reserva_id=r.id and estado in ('preparado','solicitado')) then return jsonb_build_object('ok',false,'error','Hay una cancelación pendiente. Resuélvela primero.'); end if;
 perform 1 from public.hila_lugares where reserva_id=r.id and salida_id=p_salida_id and numero=p_numero and estado='activo' for update;
 if not found then return jsonb_build_object('ok',false,'error','El lugar ya no está activo.'); end if;
 select * into s from public.salidas where id=p_salida_id for update;
 if not found then return jsonb_build_object('ok',false,'error','Salida no disponible.'); end if;
 ahora:=clock_timestamp(); aviso:=p_aviso at time zone 'America/Mexico_City';
 select * into c from public.hila_cesiones_prod where reserva_id=r.id and salida_id=s.id and numero=p_numero and revocado_en is null for update;
 if p_operacion='renovar' then
  if c.id is null or c.completado_en is not null or c.inicio_en<=ahora then return jsonb_build_object('ok',false,'error','El enlace ya no se puede renovar.'); end if;
  inicio:=c.inicio_en;
 else
  if c.id is not null then return jsonb_build_object('ok',false,'error','Este lugar ya fue cedido; renueva su enlace si sigue pendiente.'); end if;
  if s.hora_salida is null and p_hora is null then return jsonb_build_object('ok',false,'error','Captura la hora real de salida.'); end if;
  if s.hora_salida is not null and p_hora is not null and p_hora<>s.hora_salida then return jsonb_build_object('ok',false,'error','La hora ya fue registrada; consulta de nuevo la salida.'); end if;
  inicio:=(s.fecha_salida+coalesce(s.hora_salida,p_hora)) at time zone 'America/Mexico_City';
  if aviso is null or aviso>ahora or aviso<r.pagada_en or aviso>inicio-interval '48 hours' or inicio<=ahora then
   return jsonb_build_object('ok',false,'error','La solicitud debe recibirse al menos 48 horas antes de la salida y procesarse antes del inicio.');
  end if;
  if s.hora_salida is null then update public.salidas set hora_salida=p_hora where id=s.id; end if;
 end if;
 tok:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
 fin:=least(ahora+interval '7 days',inicio);
 if p_operacion='renovar' then
  update public.hila_cesiones_prod set token_hash=sha256(convert_to(tok,'UTF8')),token_emitido_en=ahora,expira_en=fin where id=c.id returning id into nuevo;
 else
  insert into public.hila_cesiones_prod(reserva_id,salida_id,numero,operador_id,aviso_en,inicio_en,token_hash,token_emitido_en,expira_en)
  values(r.id,s.id,p_numero,u,aviso,inicio,sha256(convert_to(tok,'UTF8')),ahora,fin) returning id into nuevo;
  -- Si conserva otra salida, conserva su invitación individual para esa salida.
  if not public.hila_lugar_original_activo_prod(r.id,p_numero) then
   delete from public.hila_accesos_participante a using public.participantes p where a.participante_id=p.id and p.reserva_id=r.id and p.numero=p_numero and a.consumido_en is null;
  end if;
  -- No enviar avisos de registro/grupo antiguos que describen al titular previo.
  update public.hila_correos_prod set estado='cancelado',finalizado_en=ahora
   where reserva_id=r.id and tipo in ('registro_individual','grupo_listo') and estado='pendiente';
 end if;
 return jsonb_build_object('ok',true,'ambiente','produccion','id',nuevo,'token',tok,'expira_en',fin);
end $fn$;
-- Listado sólo para operadores; nunca devuelve hash, token ni datos sensibles.
create function public.hila_cesiones_reserva_interno_prod(p_reserva_id uuid,p_usuario uuid)
returns jsonb language sql stable set search_path='' as $fn$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'numero',c.numero,'salida_id',c.salida_id,
 'estado',case when l.estado<>'activo' then 'cancelado' when c.completado_en is null then 'pendiente' else 'completado' end,
 'nombre',case when l.estado='activo' and c.completado_en is not null then concat_ws(' ',c.perfil->>'nombre',c.perfil->>'apellido') end,
 'ficha_disponible',l.estado='activo' and c.completado_en is not null and c.consentimiento_revocado_en is null and exists(select 1 from public.hila_manager_usuarios u where u.usuario_id=p_usuario and u.activo and u.fichas_autorizadas)) order by c.numero,c.salida_id),'[]'::jsonb)
 from public.hila_cesiones_prod c join public.hila_lugares l on (l.reserva_id,l.salida_id,l.numero)=(c.reserva_id,c.salida_id,c.numero)
 where c.reserva_id=p_reserva_id and c.revocado_en is null;
$fn$;


create or replace function public.hila_consultar_organizador_prod(p_token text)
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare rid uuid; personas jsonb;
begin
 if p_token is null or p_token !~ '^[a-f0-9]{64}$' then return jsonb_build_object('ok',false); end if;
 select reserva_id into rid from public.hila_accesos_organizador where token_hash=sha256(convert_to(p_token,'UTF8')) and expira_en>now();
 if rid is null or not public.hila_registro_reserva_elegible(rid) then return jsonb_build_object('ok',false); end if;
 select coalesce(jsonb_agg(jsonb_build_object('numero',p.numero,'registro_completo',p.estado='completado',
 'activo',public.hila_lugar_original_activo_prod(rid,p.numero),'cedido',exists(select 1 from public.hila_cesiones_prod c where c.reserva_id=rid and c.numero=p.numero and c.revocado_en is null and public.hila_cesion_activa_interno_prod(c.id))) order by p.numero),'[]'::jsonb)
 into personas from public.participantes p where p.reserva_id=rid;
 return jsonb_build_object('ok',true,'ambiente','produccion','participantes',personas);
end $fn$;

create or replace function public.hila_emitir_invitacion_prod(p_token_organizador text,p_numero integer)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare rid uuid; pid uuid; tok text; ahora timestamptz:=clock_timestamp(); expira timestamptz:=ahora+interval '7 days';
begin
 if p_token_organizador is null or p_token_organizador !~ '^[a-f0-9]{64}$' or p_numero is null or p_numero not between 1 and 6 then return jsonb_build_object('ok',false); end if;
 select reserva_id into rid from public.hila_accesos_organizador where token_hash=sha256(convert_to(p_token_organizador,'UTF8'));
 if rid is null then return jsonb_build_object('ok',false); end if;
 perform 1 from public.reservas where id=rid for update;
 if not public.hila_registro_reserva_elegible(rid) or not exists(select 1 from public.hila_accesos_organizador a where a.reserva_id=rid
 and a.token_hash=sha256(convert_to(p_token_organizador,'UTF8')) and a.expira_en>clock_timestamp()) then return jsonb_build_object('ok',false); end if;
 select p.id into pid from public.participantes p where p.reserva_id=rid and p.numero=p_numero and p.estado='pendiente' and public.hila_lugar_original_activo_prod(rid,p.numero) for update;
 if pid is null then return jsonb_build_object('ok',false); end if;
 tok:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
 insert into public.hila_accesos_participante(participante_id,token_hash,emitido_en,expira_en)
 values(pid,sha256(convert_to(tok,'UTF8')),ahora,expira)
 on conflict(participante_id) do update set token_hash=excluded.token_hash,emitido_en=excluded.emitido_en,expira_en=excluded.expira_en,consumido_en=null;
 return jsonb_build_object('ok',true,'token',tok,'expira_en',expira,'numero',p_numero);
end $fn$;

create or replace function public.hila_validar_invitacion_prod(p_token text)
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare n integer; version text;
begin
 if p_token is null or p_token !~ '^[a-f0-9]{64}$' then return jsonb_build_object('ok',false); end if;
 select c.numero into n from public.hila_cesiones_prod c
 where c.token_hash=sha256(convert_to(p_token,'UTF8')) and c.completado_en is null and c.expira_en>now()
 and public.hila_cesion_activa_interno_prod(c.id) and public.hila_registro_reserva_elegible(c.reserva_id);
 if found then
  select registro_version into version from public.hila_configuracion where id and registro_habilitado;
  if not found then return jsonb_build_object('ok',false); end if;
  return jsonb_build_object('ok',true,'ambiente','produccion','numero',n,'version',version,'cesion',true);
 end if;
 select p.numero into n from public.hila_accesos_participante a join public.participantes p on p.id=a.participante_id
 where a.token_hash=sha256(convert_to(p_token,'UTF8')) and a.consumido_en is null and a.expira_en>now()
 and p.estado='pendiente' and public.hila_registro_reserva_elegible(p.reserva_id)
 and public.hila_lugar_original_activo_prod(p.reserva_id,p.numero);
 if n is null then return jsonb_build_object('ok',false); end if;
 select registro_version into version from public.hila_configuracion where id;
 return jsonb_build_object('ok',true,'ambiente','produccion','numero',n,'version',version);
end $fn$;

create or replace function public.hila_completar_perfil_prod(p_token text,p_perfil jsonb)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare pid uuid; rid uuid; a public.hila_accesos_participante%rowtype; p public.participantes%rowtype; version text; ahora timestamptz:=clock_timestamp(); cedido public.hila_cesiones_prod%rowtype; cid uuid;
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
 select c.id,c.reserva_id into cid,rid from public.hila_cesiones_prod c where c.token_hash=sha256(convert_to(p_token,'UTF8'));
 if found then
  perform 1 from public.reservas where id=rid for update;
  select * into cedido from public.hila_cesiones_prod where id=cid for update;
  select registro_version into version from public.hila_configuracion where id and registro_habilitado for share;
  ahora:=clock_timestamp();
  if not found or version is distinct from p_perfil->>'version' or not public.hila_registro_reserva_elegible(rid)
   or cedido.token_hash is distinct from sha256(convert_to(p_token,'UTF8'))
   or cedido.completado_en is not null or cedido.expira_en<=ahora or not public.hila_cesion_activa_interno_prod(cid) then
   return jsonb_build_object('ok',false);
  end if;
  update public.hila_cesiones_prod set perfil=p_perfil,completado_en=ahora where id=cid;
  return jsonb_build_object('ok',true,'ambiente','produccion','registro_completo',true,'cesion',true);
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
 or p.estado<>'pendiente' or not public.hila_lugar_original_activo_prod(rid,p.numero) then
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

create or replace function public.hila_manager_ficha_disponible_prod(p_participante_id uuid,p_usuario_id uuid)
returns boolean language sql stable security definer set search_path='' as $fn$
 select exists(select 1 from public.hila_manager_usuarios u where u.usuario_id=p_usuario_id and u.activo and u.fichas_autorizadas)
 and (exists(select 1 from public.participantes p
 join public.reservas r on r.id=p.reserva_id
 join public.fichas_salud f on f.participante_id=p.id and f.consentimiento_revocado_en is null
 join public.contactos_emergencia c on c.participante_id=p.id
 where p.id=p_participante_id and p.estado='completado' and r.estado='pagada'
 and public.hila_lugar_original_activo_prod(r.id,p.numero)) or exists(select 1 from public.hila_cesiones_prod c where c.id=p_participante_id and c.completado_en is not null and c.consentimiento_revocado_en is null and public.hila_cesion_activa_interno_prod(c.id)));
$fn$;

create or replace function public.hila_manager_ficha_prod(p_participante_id uuid,p_accion text)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare u uuid; ficha jsonb;
begin
 u:=public.hila_manager_autorizar();
 if not exists(select 1 from public.hila_manager_usuarios where usuario_id=u and activo and fichas_autorizadas) then return jsonb_build_object('ok',false,'error','Acceso a ficha no autorizado.'); end if;
 if p_accion is null or p_accion not in ('consultar','exportar') then return jsonb_build_object('ok',false,'error','Accion invalida.'); end if;
 select jsonb_build_object('numero',c.numero,'nombre',c.perfil->>'nombre','apellido',c.perfil->>'apellido','correo',c.perfil->>'correo','celular',c.perfil->>'celular',
 'mayor_de_edad',true,'marketing',c.perfil->'marketing','fotos',c.perfil->'fotos','completado_en',c.completado_en,
 'seguro_gastos_medicos',c.perfil->'seguro','experiencia_previa',c.perfil->>'experiencia','condicion_fisica',c.perfil->>'condicion','padecimientos_cirugias',c.perfil->>'padecimientos','alergias',c.perfil->>'alergias','estatura_cm',c.perfil->'altura','peso_kg',c.perfil->'peso','tipo_sangre',c.perfil->>'sangre',
 'contacto_emergencia',c.perfil->>'contacto_nombre','telefono_emergencia',c.perfil->>'contacto_celular','contacto_informado',true,
 'aviso_version',c.perfil->>'version','aviso_aceptado_en',c.completado_en,'consentimiento_version',c.perfil->>'version','consentimiento_otorgado_en',c.completado_en)
 into ficha from public.hila_cesiones_prod c where c.id=p_participante_id and c.completado_en is not null and c.consentimiento_revocado_en is null and public.hila_cesion_activa_interno_prod(c.id);
 if found then
  insert into public.hila_cesion_ficha_auditoria_prod(usuario_id,cesion_id,accion) values(u,p_participante_id,p_accion);
  return jsonb_build_object('ok',true,'ambiente','produccion','ficha',ficha);
 end if;
 select jsonb_build_object('numero',p.numero,'nombre',p.nombre,'apellido',p.apellido,'correo',p.correo,'celular',p.celular,'mayor_de_edad',p.mayor_de_edad,'marketing',p.marketing,'fotos',p.fotos,'completado_en',p.completado_en,
 'seguro_gastos_medicos',f.seguro_gastos_medicos,'experiencia_previa',f.experiencia_previa,'condicion_fisica',f.condicion_fisica,'padecimientos_cirugias',f.padecimientos_cirugias,'alergias',f.alergias,'estatura_cm',f.estatura_cm,'peso_kg',f.peso_kg,'tipo_sangre',f.tipo_sangre,
 'contacto_emergencia',c.nombre,'telefono_emergencia',c.celular,'contacto_informado',c.contacto_informado,'aviso_version',p.aviso_version,'aviso_aceptado_en',p.aviso_aceptado_en,'consentimiento_version',f.consentimiento_version,'consentimiento_otorgado_en',f.consentimiento_otorgado_en)
 into ficha from public.participantes p join public.reservas r on r.id=p.reserva_id join public.fichas_salud f on f.participante_id=p.id and f.consentimiento_revocado_en is null
 join public.contactos_emergencia c on c.participante_id=p.id
 where p.id=p_participante_id and p.estado='completado' and r.estado='pagada' and public.hila_lugar_original_activo_prod(r.id,p.numero);
 if ficha is null then return jsonb_build_object('ok',false,'error','Ficha no disponible.'); end if;
 insert into public.hila_fichas_auditoria(usuario_id,participante_id,accion) values(u,p_participante_id,p_accion);
 return jsonb_build_object('ok',true,'ambiente','produccion','ficha',ficha);
end $fn$;

create or replace function public.hila_manager_reporte_prod(p_experiencia text,p_desde date,p_hasta date,p_estado text,p_incluir_fichas boolean)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare u uuid; posiciones jsonb; personas jsonb; salidas jsonb; fichas jsonb:='[]'::jsonb; x jsonb; f jsonb; pid uuid; filtros jsonb;
begin
 u:=public.hila_manager_autorizar();
 if p_estado is null or p_estado not in ('todos','completos','pendientes') or p_incluir_fichas is null
 or (p_desde is not null and p_hasta is not null and p_desde>p_hasta)
 or (p_experiencia is not null and not exists(select 1 from public.experiencias where id=p_experiencia))
 then return jsonb_build_object('ok',false,'error','Filtros inválidos.'); end if;
 if p_incluir_fichas and not exists(select 1 from public.hila_manager_usuarios where usuario_id=u and activo and fichas_autorizadas)
 then return jsonb_build_object('ok',false,'error','Tu cuenta no está autorizada para exportar fichas de salud.'); end if;
 filtros:=jsonb_build_object('experiencia',p_experiencia,'desde',p_desde,'hasta',p_hasta,'estado',p_estado);
 with posiciones_filtradas as materialized (
  select p.id as participante_id,p.numero,p.estado as registro,
   case when p.estado='completado' then nullif(btrim(concat_ws(' ',p.nombre,p.apellido)),'') else null end as nombre,
   r.id as reserva_id,r.nombre_comprador as organizador,r.pagada_en as fecha_compra,
   (select i.orden_id from public.hila_checkout_intentos i where i.reserva_id=r.id and i.estado='confirmado' limit 1) as orden_id,
   s.id as salida_id,e.id as experiencia_id,e.nombre as experiencia,s.fecha_salida,s.fecha_regreso,s.capacidad
  from public.hila_lugares l
  join public.reservas r on r.id=l.reserva_id and r.estado='pagada'
  join public.hila_asistencia_personas_prod p on (p.reserva_id,p.salida_id,p.numero)=(l.reserva_id,l.salida_id,l.numero)
  join public.salidas s on s.id=l.salida_id
  join public.experiencias e on e.id=s.experiencia_id
  where l.estado='activo' and (p_experiencia is null or e.id=p_experiencia)
   and (p_desde is null or s.fecha_salida>=p_desde) and (p_hasta is null or s.fecha_salida<=p_hasta)
   and (p_estado='todos' or (p_estado='completos' and p.estado='completado') or (p_estado='pendientes' and p.estado='pendiente'))
  order by s.fecha_salida,e.nombre,s.id,r.id,p.numero
  limit 2001
 ), directorio as (
  select distinct participante_id,numero,registro,nombre,reserva_id,organizador,fecha_compra,orden_id from posiciones_filtradas
 ), fechas as (
  select salida_id,experiencia_id,experiencia,fecha_salida,fecha_regreso,capacidad,
   count(*) as incluidos,count(*) filter(where registro='completado') as completos
  from posiciones_filtradas group by salida_id,experiencia_id,experiencia,fecha_salida,fecha_regreso,capacidad
 )
 select
  coalesce((select jsonb_agg(to_jsonb(q) order by q.fecha_salida,q.experiencia,q.salida_id,q.reserva_id,q.numero) from posiciones_filtradas q),'[]'::jsonb),
  coalesce((select jsonb_agg(to_jsonb(d) order by d.fecha_compra,d.reserva_id,d.numero) from directorio d),'[]'::jsonb),
  coalesce((select jsonb_agg(to_jsonb(z)||jsonb_build_object('ocupados',(select count(*) from public.hila_lugares l join public.reservas r on r.id=l.reserva_id and r.estado='pagada' where l.salida_id=z.salida_id and l.estado='activo')) order by z.fecha_salida,z.experiencia,z.salida_id) from fechas z),'[]'::jsonb)
 into posiciones,personas,salidas;
 if jsonb_array_length(posiciones)>2000 or jsonb_array_length(personas)>500 then
  return jsonb_build_object('ok',false,'error','El reporte supera 500 participantes o 2000 lugares. Selecciona una experiencia o un intervalo de fechas más pequeño.');
 end if;
 if p_incluir_fichas then
  for x in select value from jsonb_array_elements(personas) where value->>'registro'='completado' loop
   pid:=(x->>'participante_id')::uuid;
   if public.hila_manager_ficha_disponible_prod(pid,u) then
    f:=public.hila_manager_ficha_prod(pid,'exportar');
    if f->>'ok' is distinct from 'true' then return jsonb_build_object('ok',false,'error','No se pudo confirmar la autorización de todas las fichas.'); end if;
    fichas:=fichas||jsonb_build_array(jsonb_build_object('participante_id',pid,'ficha',f->'ficha'));
   end if;
  end loop;
 end if;
 insert into public.hila_reportes_auditoria(usuario_id,filtros,incluye_fichas,participantes,lugares,fichas)
 values(u,filtros,p_incluir_fichas,jsonb_array_length(personas),jsonb_array_length(posiciones),jsonb_array_length(fichas));
 return jsonb_build_object('ok',true,'ambiente','produccion','filtros',filtros,'generado_en',clock_timestamp(),'incluye_fichas',p_incluir_fichas,
 'lugares',posiciones,'participantes',personas,'salidas',salidas,'fichas',fichas);
end $fn$;

create or replace function public.hila_manager_asistencia_prod(p_reserva_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare r public.reservas%rowtype; salidas jsonb; personas jsonb; u uuid;
begin
 u:=public.hila_manager_autorizar();
 select * into r from public.reservas where id=p_reserva_id and estado in ('pagada','reembolsada','cancelada') and exists(select 1 from public.hila_checkout_intentos i where i.reserva_id=p_reserva_id and i.estado='confirmado');
 if not found then return jsonb_build_object('ok',false,'error','Reserva no disponible.'); end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'nombre',e.nombre,'fecha',s.fecha_salida,'hora_salida',s.hora_salida,'precio_centavos',d.precio_unitario_centavos) order by s.fecha_salida,s.id),'[]'::jsonb) into salidas
 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id where d.reserva_id=r.id;
 select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'numero',p.numero,'estado',case when not exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo') then 'cancelado' else p.estado end,
 'nombre_completo',case when p.estado='completado' then nullif(btrim(concat_ws(' ',p.nombre,p.apellido)),'') else null end,
 'registro_completo',p.estado='completado','ficha_disponible',public.hila_manager_ficha_disponible_prod(p.id,u),
 'salidas_canceladas',array(select l.salida_id from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='cancelado' order by l.salida_id)) order by p.numero),'[]'::jsonb) into personas
 from public.participantes p where p.reserva_id=r.id;
 if jsonb_array_length(personas)<>r.cantidad or jsonb_array_length(salidas)=0 or
 (select count(*) from public.hila_lugares where reserva_id=r.id)<>r.cantidad*jsonb_array_length(salidas)
 then return jsonb_build_object('ok',false,'error','Asignaciones pendientes de revision.'); end if;
 return jsonb_build_object('ok',true,'ambiente','produccion','estado_reserva',r.estado,'cancelacion_por_experiencia',true,
 'salidas',salidas,'participantes',personas,'casos',public.hila_cancelaciones_historial_prod(r.id),'cesiones',public.hila_cesiones_reserva_interno_prod(r.id,u),'cesiones_habilitadas',exists(select 1 from public.hila_configuracion where id and cesiones_habilitadas) and exists(select 1 from public.hila_manager_usuarios where usuario_id=u and activo and reembolsos_autorizados),'reserva_id',r.id);
end $fn$;

create or replace function public.hila_manager_panel()
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare filas jsonb; metricas jsonb; u uuid;
begin
 u:=public.hila_manager_autorizar();
 if exists(select 1 from public.reservas r where r.estado='pagada' and not public.hila_reserva_liquidada_interno_prod(r.id)) then raise exception 'Hay compras pendientes de conciliacion administrativa'; end if;
 with recientes as (
  select r.*,i.orden_id from public.reservas r join public.hila_checkout_intentos i on i.reserva_id=r.id
  where r.estado in ('pagada','reembolsada','cancelada') and i.estado='confirmado' order by r.pagada_en desc,r.id limit 100
 )
 select coalesce(jsonb_agg(jsonb_build_object(
 'id',r.id,'orden_id',r.orden_id,'nombre_organizador',r.nombre_comprador,'cantidad',r.cantidad,'total_centavos',r.total_centavos,
 'pagada_en',r.pagada_en,'estado',r.estado,
 'saldo_aplicado_centavos',coalesce((select a.importe_centavos from public.hila_saldo_aplicaciones_prod a join public.hila_checkout_intentos j on j.id=a.intento_id where j.reserva_id=r.id and a.estado='consumido'),0),
 'cobro_mp_centavos',coalesce((select p.monto_centavos from public.pagos p where p.reserva_id=r.id and p.orden_proveedor=r.orden_id and p.verificado_en is not null),0),
 'saldo_emitido_centavos',coalesce((select sum(s.importe_centavos) from public.hila_saldos_prod s join public.hila_cancelaciones_prod c on c.id=s.cancelacion_id where c.reserva_id=r.id and c.estado='aplicado'),0),
 'dinero_devuelto_centavos',coalesce((select sum(c.importe_mp_centavos) from public.hila_cancelaciones_prod c where c.reserva_id=r.id and c.estado='aplicado' ),0),'cantidad_activa',(select count(distinct p.id) from public.hila_asistencia_personas_prod p where p.reserva_id=r.id),
 'registros_actuales',(select count(distinct p.id) from public.hila_asistencia_personas_prod p where p.reserva_id=r.id and p.estado='completado'),'reembolso_parcial_centavos',(select coalesce(sum(c.importe_centavos),0) from public.hila_cancelaciones_prod c where c.reserva_id=r.id and c.estado='aplicado'), 'casos_pendientes',(select count(*) from public.hila_cancelaciones_prod c where c.reserva_id=r.id and c.estado in ('preparado','solicitado')),
 'experiencias',(select coalesce(jsonb_agg(jsonb_build_object('salida_id',s.id,'nombre',e.nombre,'fecha',s.fecha_salida,
 'lugares_activos',(select count(*) from public.hila_lugares l where l.reserva_id=r.id and l.salida_id=s.id and l.estado='activo'),'lugares_originales',d.cantidad) order by s.fecha_salida,e.nombre),'[]'::jsonb)
 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id where d.reserva_id=r.id),
 'cesiones',public.hila_cesiones_reserva_interno_prod(r.id,u),'participantes',(select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'numero',p.numero,'estado',case when not exists(select 1 from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='activo') then 'cancelado' else p.estado end,
 'nombre_completo',case when p.estado='completado' then nullif(btrim(concat_ws(' ',p.nombre,p.apellido)),'') else null end,
 'ficha_disponible',public.hila_manager_ficha_disponible_prod(p.id,u),
 'salidas_canceladas',array(select l.salida_id from public.hila_lugares l where l.reserva_id=r.id and l.numero=p.numero and l.estado='cancelado' order by l.salida_id)) order by p.numero),'[]'::jsonb)
 from public.participantes p where p.reserva_id=r.id),'correos_enviados',0
 ) order by r.pagada_en desc,r.id),'[]'::jsonb) into filas from recientes r;
 select jsonb_build_object('reservas',count(*) filter(where r.estado='pagada'),'total_centavos',coalesce(sum(r.total_centavos-(select coalesce(sum(c.importe_centavos),0) from public.hila_cancelaciones_prod c where c.reserva_id=r.id and c.estado='aplicado')),0),
 'lugares',coalesce(sum((select count(distinct p.id) from public.hila_asistencia_personas_prod p where p.reserva_id=r.id)),0),
 'completados',coalesce(sum((select count(distinct p.id) from public.hila_asistencia_personas_prod p where p.reserva_id=r.id and p.estado='completado')),0),
 'apartados_pendientes',(select count(*) from public.reservas a where a.estado='pendiente'),
 'cobros_mp_centavos',(select coalesce(sum(p.monto_centavos),0) from public.pagos p where p.estado in ('aprobado','reembolsado') and p.verificado_en is not null),
 'devuelto_mp_centavos',(select coalesce(sum(c.importe_mp_centavos),0) from public.hila_cancelaciones_prod c where c.estado='aplicado'),
 'saldo_emitido_centavos',(select coalesce(sum(s.importe_centavos),0) from public.hila_saldos_prod s),
 'saldo_disponible_centavos',(select coalesce(sum(public.hila_saldo_importe_disponible_interno_prod(s.id)),0) from public.hila_saldos_prod s)) into metricas
 from public.reservas r where r.estado in ('pagada','cancelada','reembolsada') and exists(select 1 from public.hila_checkout_intentos i where i.reserva_id=r.id and i.estado='confirmado');
 return jsonb_build_object('ok',true,'ambiente','produccion','reservas',filas,'metricas',metricas,'cesiones_habilitadas',exists(select 1 from public.hila_configuracion where id and cesiones_habilitadas) and exists(select 1 from public.hila_manager_usuarios where usuario_id=u and activo and reembolsos_autorizados),'cancelaciones_habilitadas',((select reembolsos_habilitados and politica_cancelacion_prod='comision_real' from public.hila_configuracion where id) and exists(select 1 from public.hila_manager_usuarios where usuario_id=u and activo and reembolsos_autorizados)));
end $fn$;

create or replace function public.hila_preparar_correos_prod(p_reserva_id uuid)
returns void language plpgsql security definer set search_path='' as $fn$
begin
 if not public.hila_correo_reserva_elegible_prod(p_reserva_id) then return; end if;
 insert into public.hila_correos_prod(reserva_id,tipo,numero) values(p_reserva_id,'compra_confirmada',0) on conflict do nothing;
 if exists(select 1 from public.hila_cesiones_prod c where c.reserva_id=p_reserva_id) then return; end if;
 insert into public.hila_correos_prod(reserva_id,tipo,numero)
 select p_reserva_id,'registro_individual',p.numero from public.participantes p where p.reserva_id=p_reserva_id and p.estado='completado' on conflict do nothing;
 if not exists(select 1 from public.participantes where reserva_id=p_reserva_id and estado<>'completado') then
  insert into public.hila_correos_prod(reserva_id,tipo,numero) values(p_reserva_id,'grupo_listo',0) on conflict do nothing;
 end if;
end $fn$;


revoke all on function public.hila_lugar_original_activo_prod(uuid,integer),public.hila_cesion_activa_interno_prod(uuid),public.hila_cesiones_reserva_interno_prod(uuid,uuid),public.hila_manager_cesion_prod(uuid,uuid,integer,time,timestamp,text) from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_cesion_prod(uuid,uuid,integer,time,timestamp,text) to authenticated;
do $seguridad$ begin
 if has_function_privilege('anon','public.hila_manager_cesion_prod(uuid,uuid,integer,time,timestamp,text)','EXECUTE')
 or has_table_privilege('anon','public.hila_cesiones_prod','SELECT')
 or has_table_privilege('authenticated','public.hila_cesiones_prod','SELECT')
 or has_table_privilege('service_role','public.hila_asistencia_personas_prod','SELECT')
 or has_function_privilege('authenticated','public.hila_cesiones_reserva_interno_prod(uuid,uuid)','EXECUTE') then raise exception 'Permisos inesperados'; end if;
 if exists(select 1 from public.hila_cesiones_prod) then raise exception 'Cesiones inesperadas'; end if;
end $seguridad$;

-- Regresión transaccional: sólo datos ficticios y llamadas SQL locales.
do $regresion$
declare
 u uuid; hoy date:=(clock_timestamp() at time zone 'America/Mexico_City')::date;
 fecha date; v uuid; w uuid; i uuid:=gen_random_uuid(); rid uuid; pid uuid; cid uuid;
 x jsonb; q jsonb; ref text; o text; pay text; org text; old text; tok text; tok2 text; aviso timestamp;
 j uuid:=gen_random_uuid(); rid2 uuid; caso1 uuid:=gen_random_uuid(); caso2 uuid:=gen_random_uuid(); sid uuid; codigo text:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-',''); cid2 uuid; config_original jsonb;
 perfil jsonb:='{"nombre":"Persona ficticia","apellido":"Regresion","correo":"test@example.invalid","celular":"0000000000","mayor":true,"privacidad":true,"salud":true,"emergencia":true,"marketing":false,"fotos":false,"seguro":false,"experiencia":"primera_vez","condicion":"regular","padecimientos":"","alergias":"","altura":null,"peso":null,"sangre":"desconocido","contacto_nombre":"Contacto ficticio","contacto_celular":"0000000001","version":"REGRESION-022"}';
begin
 select to_jsonb(c) into config_original from public.hila_configuracion c where id;
 begin
  select usuario_id into u from public.hila_manager_usuarios where activo and reembolsos_autorizados and fichas_autorizadas order by usuario_id limit 1;
  if u is null then raise exception 'Se requiere operador autorizado para regresión'; end if;
  perform set_config('request.jwt.claim.sub',u::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
  select d::date into fecha from generate_series((hoy+365)::timestamp,(hoy+730)::timestamp,interval '1 day') d
  where not exists(select 1 from public.salidas s where s.experiencia_id in('vf','kay') and s.fecha_salida in(d::date,d::date+1)) order by d limit 1;
  if fecha is null then raise exception 'Sin fecha libre para regresión'; end if;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,capacidad,precio_centavos,estado_publicacion,venta_habilitada)
  values('vf',fecha,fecha,4,100000,'abierta',true) returning id into v;
  insert into public.salidas(experiencia_id,fecha_salida,fecha_regreso,capacidad,precio_centavos,estado_publicacion,venta_habilitada)
  values('kay',fecha+1,fecha+1,4,100000,'abierta',true) returning id into w;
  update public.hila_configuracion set ventas_habilitadas=true,saldos_habilitados=true,cesiones_habilitadas=true,registro_habilitado=true,registro_version='REGRESION-022',politica_cancelacion_prod='comision_real',reembolsos_habilitados=true where id;
  x:=public.hila_preparar_checkout_prod(i,array[v,w],1,'Regresion cesion','qa@example.invalid',190000);
  if x->>'ok' is distinct from 'true' then raise exception 'Checkout de regresión'; end if;
  rid:=(x->>'reserva_id')::uuid;ref:=x->>'referencia_externa';o:='ORDREG'||upper(replace(i::text,'-',''));pay:='PAYREG'||upper(replace(i::text,'-',''));
  x:=public.hila_asociar_orden_prod(i,o,ref,190000);if x->>'ok' is distinct from 'true' then raise exception 'Asociación de regresión'; end if;
  x:=public.hila_confirmar_pago_prod(i,o,pay,ref,190000,190000,1,true);if x->>'ok' is distinct from 'true' then raise exception 'Confirmación de regresión'; end if;
  select id into strict pid from public.participantes where reserva_id=rid and numero=1;
  x:=public.hila_emitir_acceso_organizador_prod(rid);org:=x->>'token';
  x:=public.hila_emitir_invitacion_prod(org,1);old:=x->>'token';
  if old is null then raise exception 'Invitación original no disponible';end if;
  aviso:=clock_timestamp() at time zone 'America/Mexico_City';
  x:=public.hila_manager_cesion_prod(rid,v,1,'06:00',aviso+interval '1 day','crear');
  if x->>'ok' is distinct from 'false' then raise exception 'Aviso futuro aceptado'; end if;
  x:=public.hila_manager_cesion_prod(rid,v,1,'06:00',aviso,'crear');tok:=x->>'token';cid:=(x->>'id')::uuid;
  if x->>'ok' is distinct from 'true' or tok is null or public.hila_ocupacion(v)<>1 or public.hila_ocupacion(w)<>1 then raise exception 'Cesión o cupos incorrectos'; end if;
  if public.hila_validar_invitacion_prod(old)->>'ok' is distinct from 'true' then raise exception 'El titular perdió su otra salida';end if;
  if public.hila_validar_invitacion_prod(tok)->>'cesion' is distinct from 'true' then raise exception 'Token cedido no válido';end if;
  if public.hila_manager_cesion_prod(rid,v,1,'06:00',aviso,'crear')->>'ok' is distinct from 'false' then raise exception 'Doble cesión'; end if;
  x:=public.hila_manager_cesion_prod(rid,v,1,null,null,'renovar');tok2:=x->>'token';
  if tok2 is null or tok2=tok or public.hila_validar_invitacion_prod(tok)->>'ok' is distinct from 'false' then raise exception 'Renovación incorrecta';end if;
  x:=public.hila_completar_perfil_prod(tok2,perfil);
  if x->>'cesion' is distinct from 'true' or not public.hila_manager_ficha_disponible_prod(cid,u) then raise exception 'Registro de cesión';end if;
  if public.hila_manager_ficha_disponible_prod(pid,u) then raise exception 'Ficha de cesión mezclada con titular';end if;
  x:=public.hila_manager_ficha_prod(cid,'consultar');
  if x->'ficha'->>'nombre' is distinct from 'Persona ficticia' then raise exception 'Ficha cedida incorrecta';end if;
  if not exists(select 1 from public.hila_asistencia_personas_prod where reserva_id=rid and salida_id=v and id=cid)
  or not exists(select 1 from public.hila_asistencia_personas_prod where reserva_id=rid and salida_id=w and id=pid)
  or (select count(*) from public.pagos where reserva_id=rid)<>1 then raise exception 'Asignación o pago alterados';end if;
  x:=public.hila_manager_reporte_prod('vf',fecha,fecha,'todos',true);
  if x->>'ok' is distinct from 'true' or not exists(select 1 from jsonb_array_elements(x->'participantes') e where e->>'participante_id'=cid::text) then raise exception 'Reporte no incluye nueva persona';end if;
  x:=public.hila_manager_cesion_prod(rid,w,1,'06:00',clock_timestamp() at time zone 'America/Mexico_City','crear');
  if x->>'ok' is distinct from 'true' or public.hila_validar_invitacion_prod(old)->>'ok' is distinct from 'false' then raise exception 'El antiguo token no fue revocado';end if;
  if public.hila_ocupacion(v)<>1 or public.hila_ocupacion(w)<>1 then raise exception 'Inventario alterado';end if;
  -- La cancelación después de ceder ambas salidas sigue imputada al comprador.
  q:=public.hila_manager_cancelacion_prod(rid,array[v,w],array[1],'cliente',hoy,null,null,null,null,null,'saldo');
  if q->>'total_estimado_centavos' is distinct from '190000' then raise exception 'Cotización tras cesión';end if;
  x:=public.hila_manager_cancelacion_prod(rid,array[v,w],array[1],'cliente',hoy,caso1,190000,hoy,null,null,'saldo');
  if x->>'estado' is distinct from 'preparado' then raise exception 'Cancelación tras cesión';end if;
  x:=public.hila_manager_cancelacion_caso_prod(caso1,'iniciar');
  x:=public.hila_cancelacion_datos_prod(caso1,true);
  if x->>'enviar' is distinct from 'true' or x->>'importe_centavos' is distinct from '0' then raise exception 'Conciliación sintética no debe enviar dinero';end if;
  x:=public.hila_cancelacion_aplicar_fuentes_prod(caso1,null,0,codigo);
  if x->>'estado' is distinct from 'aplicado' or public.hila_ocupacion(v)<>0 or public.hila_ocupacion(w)<>0 or public.hila_manager_ficha_disponible_prod(cid,u) then raise exception 'Cancelación no libera el lugar cedido';end if;
  select id into strict sid from public.hila_saldos_prod where cancelacion_id=caso1;
  if public.hila_saldo_importe_disponible_interno_prod(sid)<>190000 then raise exception 'Saldo original incorrecto';end if;
  -- Compra íntegramente con saldo, cesión de su único lugar, registro y restitución.
  x:=public.hila_saldo_preparar_checkout_interno_prod(j,array[v],1,'Regresion cesion','qa@example.invalid',100000,codigo,100000);
  if x->>'ok' is distinct from 'true' then raise exception 'Checkout con saldo';end if;
  rid2:=(x->>'reserva_id')::uuid;
  x:=public.hila_saldo_confirmar_total_interno_prod(j);
  if x->>'ok' is distinct from 'true' or public.hila_saldo_importe_disponible_interno_prod(sid)<>90000 then raise exception 'Confirmación saldo total';end if;
  x:=public.hila_emitir_acceso_organizador_prod(rid2);org:=x->>'token';
  x:=public.hila_emitir_invitacion_prod(org,1);old:=x->>'token';
  if old is null then raise exception 'Invitación de compra con saldo';end if;
  x:=public.hila_manager_cesion_prod(rid2,v,1,'06:00',clock_timestamp() at time zone 'America/Mexico_City','crear');tok2:=x->>'token';cid2:=(x->>'id')::uuid;
  if x->>'ok' is distinct from 'true' or tok2 is null or public.hila_ocupacion(v)<>1 or public.hila_saldo_importe_disponible_interno_prod(sid)<>90000
  or public.hila_validar_invitacion_prod(old)->>'ok' is distinct from 'false' or exists(select 1 from public.pagos where reserva_id=rid2) then raise exception 'Cesión de saldo total alteró reserva o crédito';end if;
  x:=public.hila_completar_perfil_prod(tok2,perfil);
  if x->>'cesion' is distinct from 'true' or not public.hila_manager_ficha_disponible_prod(cid2,u) then raise exception 'Ficha cesión saldo';end if;
  update public.hila_cesiones_prod set consentimiento_revocado_en=clock_timestamp() where id=cid2;
  if public.hila_manager_ficha_disponible_prod(cid2,u) or public.hila_manager_ficha_prod(cid2,'consultar')->>'ok' is distinct from 'false' then raise exception 'Ficha con consentimiento revocado visible';end if;
  q:=public.hila_manager_cancelacion_prod(rid2,array[v],array[1],'cliente',hoy,null,null,null,null,null,'reembolso');
  if q->>'saldo_restituido_centavos' is distinct from '100000' or q->>'reembolso_mp_base_centavos' is distinct from '0' then raise exception 'Restitución de saldo tras cesión';end if;
  x:=public.hila_manager_cancelacion_prod(rid2,array[v],array[1],'cliente',hoy,caso2,100000,hoy,null,null,'reembolso');
  if x->>'estado' is distinct from 'preparado' then raise exception 'Preparación restitución';end if;
  x:=public.hila_manager_cancelacion_caso_prod(caso2,'iniciar');
  x:=public.hila_cancelacion_datos_prod(caso2,true);
  if x->>'enviar' is distinct from 'true' or x->>'importe_centavos' is distinct from '0' then raise exception 'Conciliación sintética no debe enviar dinero';end if;
  x:=public.hila_cancelacion_aplicar_fuentes_prod(caso2,null,0,replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-',''));
  if x->>'estado' is distinct from 'aplicado' or public.hila_saldo_importe_disponible_interno_prod(sid)<>190000 or public.hila_ocupacion(v)<>0 or public.hila_manager_ficha_disponible_prod(cid2,u) then raise exception 'Restitución o cupo final incorrecto';end if;
  raise exception using errcode='PZ022',message='ROLLBACK_REGRESION_022';
 exception when sqlstate 'PZ022' then
  if sqlerrm<>'ROLLBACK_REGRESION_022' then raise;end if;
 end;
 if exists(select 1 from public.hila_configuracion where cesiones_habilitadas)
 or exists(select 1 from public.hila_cesiones_prod)
 or exists(select 1 from public.reservas where id in(rid,rid2))
 or exists(select 1 from public.hila_saldos_prod where id=sid)
 or (select to_jsonb(c) from public.hila_configuracion c where id) is distinct from config_original
 or exists(select 1 from public.salidas where id in(v,w)) then raise exception 'Regresión no revertida';end if;
end $regresion$;
commit;
select 'HILA PROD: cesiones verificadas (sin activar)' resultado,
 (select cesiones_habilitadas from public.hila_configuracion where id) cesiones_habilitadas,
 (select count(*) from public.hila_cesiones_prod) cesiones,
 (select ventas_habilitadas from public.hila_configuracion where id) ventas_habilitadas,
 (select saldos_habilitados from public.hila_configuracion where id) saldos_habilitados;
