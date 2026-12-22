-- HILA / fase 2.2. Ejecutar después de 202612220001_hila_initial.sql.
-- Estructura vacía de desarrollo: no captura datos reales ni concede acceso
-- a las fichas. Antes de producción, aprobar finalidad, consentimiento,
-- autenticación, permisos internos, conservación y eliminación.
begin;

create table public.fichas_salud (
  participante_id uuid primary key references public.participantes(id),
  seguro_gastos_medicos boolean,
  experiencia_previa text check (experiencia_previa in ('primera_vez','alguna_vez','seguido')),
  condicion_fisica text check (condicion_fisica in ('basica','regular','buena','muy_buena')),
  padecimientos_cirugias text check (char_length(padecimientos_cirugias) <= 500),
  alergias text check (char_length(alergias) <= 300),
  estatura_cm smallint check (estatura_cm > 0),
  peso_kg numeric(5,1) check (peso_kg > 0),
  tipo_sangre text check (tipo_sangre in
    ('O+','O-','A+','A-','B+','B-','AB+','AB-','desconocido')),
  -- Consentimiento individual: referencia a evidencia del mecanismo de
  -- autenticación, nunca guardar el token o la contraseña.
  consentimiento_version text not null check (char_length(btrim(consentimiento_version)) > 0),
  consentimiento_otorgado_en timestamptz not null,
  consentimiento_evidencia_ref text not null check (char_length(btrim(consentimiento_evidencia_ref)) > 0),
  consentimiento_revocado_en timestamptz,
  creado_en timestamptz not null default now(),
  check (consentimiento_revocado_en is null or consentimiento_revocado_en >= consentimiento_otorgado_en)
);

create table public.contactos_emergencia (
  participante_id uuid primary key references public.participantes(id),
  nombre text not null check (char_length(btrim(nombre)) between 1 and 100),
  celular text not null check (char_length(btrim(celular)) between 3 and 16),
  contacto_informado boolean not null check (contacto_informado is true),
  creado_en timestamptz not null default now()
);

-- Sin permisos para roles de cliente ni service_role hasta diseñar el
-- mecanismo de acceso mínimo y sus pruebas. RLS sin políticas permisivas.
do $$
declare t text;
begin
  foreach t in array array['fichas_salud','contactos_emergencia']
  loop
    execute format('alter table public.%I enable row level security',t);
    execute format('revoke all on table public.%I from public, anon, authenticated, service_role',t);
    if has_table_privilege('anon',format('public.%I',t),'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
       or has_table_privilege('authenticated',format('public.%I',t),'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
       or has_table_privilege('service_role',format('public.%I',t),'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') then
      raise exception 'Permiso inesperado en ficha de seguridad: %',t;
    end if;
  end loop;
end $$;

commit;

-- Comprobar las dos tablas, RLS activo y ausencia de acceso SELECT por API.
select c.relname as tabla, c.relrowsecurity as rls_activo,
  has_table_privilege('anon',c.oid,'SELECT') as lectura_anon,
  has_table_privilege('authenticated',c.oid,'SELECT') as lectura_authenticated,
  has_table_privilege('service_role',c.oid,'SELECT') as lectura_service_role
from pg_class c join pg_namespace n on n.oid=c.relnamespace
where n.nspname='public' and c.relname in ('fichas_salud','contactos_emergencia')
order by c.relname;
