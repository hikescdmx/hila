-- HILA PRODUCCION | 001: base de datos vacia y cerrada
-- Derivada de 001 y 002 QA, sin catalogo, fechas, datos ni endpoints QA.
-- Ejecutar exclusivamente en Hila-prod VACIO. No habilita ventas.
-- Si una instruccion o comprobacion falla, se revierte toda la instalacion.
begin;

do $preflight$
declare t text;
begin
  foreach t in array array['experiencias','salidas','reservas','detalle_reserva','pagos','participantes','fichas_salud','contactos_emergencia','hila_configuracion']
  loop
    if to_regclass(format('public.%I', t)) is not null then
      raise exception 'Instalacion cancelada: public.% ya existe. No ejecutar sobre Hila-dev.', t;
    end if;
  end loop;
end $preflight$;

create table public.experiencias (
  id text primary key check (id ~ '^[a-z0-9_-]{2,40}$'),
  nombre text not null,
  ubicacion text not null,
  pagina text not null,
  precio_centavos integer not null check (precio_centavos > 0),
  moneda text not null default 'MXN' check (moneda = 'MXN'),
  creado_en timestamptz not null default now()
);

create table public.salidas (
  id uuid primary key default gen_random_uuid(),
  experiencia_id text not null references public.experiencias(id),
  fecha_salida date not null,
  fecha_regreso date not null check (fecha_regreso >= fecha_salida),
  capacidad integer not null check (capacidad > 0),
  venta_habilitada boolean not null default false,
  unique (experiencia_id, fecha_salida)
);

create table public.reservas (
  id uuid primary key default gen_random_uuid(),
  correo_comprador text not null check (char_length(correo_comprador) between 3 and 254),
  cantidad integer not null check (cantidad between 1 and 6),
  moneda text not null default 'MXN' check (moneda = 'MXN'),
  subtotal_centavos integer not null check (subtotal_centavos > 0),
  descuento_pct integer not null check (descuento_pct in (0,5,8,10)),
  descuento_centavos integer not null check (
    descuento_centavos = round(subtotal_centavos::numeric * descuento_pct / 100)
  ),
  total_centavos integer not null check (
    total_centavos = subtotal_centavos - descuento_centavos and total_centavos > 0
  ),
  estado text not null default 'pendiente' check (estado in
    ('pendiente','pagada','cancelada','expirada','reembolsada')),
  creado_en timestamptz not null default now(),
  expira_en timestamptz,
  pagada_en timestamptz,
  check (estado <> 'pagada' or pagada_en is not null),
  unique (id,cantidad)
);

create table public.detalle_reserva (
  reserva_id uuid not null,
  salida_id uuid not null references public.salidas(id),
  cantidad integer not null check (cantidad between 1 and 6),
  precio_unitario_centavos integer not null check (precio_unitario_centavos > 0),
  primary key (reserva_id,salida_id),
  foreign key (reserva_id,cantidad) references public.reservas(id,cantidad)
);
create index detalle_reserva_salida_idx on public.detalle_reserva(salida_id);

create table public.pagos (
  id uuid primary key default gen_random_uuid(),
  reserva_id uuid not null references public.reservas(id),
  proveedor text not null default 'mercado_pago' check (proveedor = 'mercado_pago'),
  referencia_proveedor text unique,
  estado text not null default 'pendiente' check (estado in
    ('pendiente','aprobado','rechazado','cancelado','reembolsado','contracargo')),
  monto_centavos integer not null check (monto_centavos > 0),
  moneda text not null default 'MXN' check (moneda = 'MXN'),
  verificado_en timestamptz,
  creado_en timestamptz not null default now(),
  check (estado <> 'aprobado' or (referencia_proveedor is not null and verificado_en is not null))
);
create index pagos_reserva_idx on public.pagos(reserva_id);
-- No impedir el registro de dos cobros distintos: el backend deberá detectar
-- duplicados, reconciliarlos y evitar confirmar una reserva más de una vez.

create table public.participantes (
  id uuid primary key default gen_random_uuid(),
  reserva_id uuid not null,
  cantidad_reserva integer not null,
  numero integer not null check (numero between 1 and cantidad_reserva),
  estado text not null default 'pendiente' check (estado in ('pendiente','completado')),
  nombre text,
  apellido text,
  correo text,
  celular text,
  mayor_de_edad boolean,
  aviso_version text,
  aviso_aceptado_en timestamptz,
  marketing boolean not null default false,
  fotos boolean not null default false,
  completado_en timestamptz,
  creado_en timestamptz not null default now(),
  unique (reserva_id,numero),
  foreign key (reserva_id,cantidad_reserva) references public.reservas(id,cantidad),
  check (estado <> 'completado' or (
    completado_en is not null and nullif(btrim(nombre),'') is not null
    and nullif(btrim(apellido),'') is not null and nullif(btrim(correo),'') is not null
    and nullif(btrim(celular),'') is not null and mayor_de_edad is true
    and nullif(btrim(aviso_version),'') is not null and aviso_aceptado_en is not null
  ))
);
-- El registro de salud y contacto de emergencia se definirá por separado,
-- tras revisar minimización, consentimiento, accesos y tiempos de conservación.
-- No introducir datos reales en este entorno de desarrollo.
  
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

-- Aun no hay rutas comerciales. Los RPC futuros deberan verificar este
-- interruptor en servidor para iniciar checkout, no solo consultarlo en UI.
create table public.hila_configuracion (
  id boolean primary key default true check (id is true),
  ambiente text not null default 'produccion' check (ambiente = 'produccion'),
  ventas_habilitadas boolean not null default false,
  creado_en timestamptz not null default now()
);
insert into public.hila_configuracion (id) values (true);

-- Ninguna tabla HILA queda accesible directamente por roles de API.
-- Las siguientes migraciones concederan solo los permisos necesarios,
-- a los RPC y roles requeridos por cada funcionalidad.
do $seguridad$
declare t text; r text; oid_tabla regclass;
begin
  foreach t in array array['experiencias','salidas','reservas','detalle_reserva','pagos','participantes','fichas_salud','contactos_emergencia','hila_configuracion']
  loop
    execute format('alter table public.%I enable row level security',t);
    execute format('revoke all on table public.%I from public, anon, authenticated, service_role',t);
    oid_tabla := to_regclass(format('public.%I',t));
    if not exists (select 1 from pg_class where oid=oid_tabla and relrowsecurity) then
      raise exception 'RLS no activo: %', t;
    end if;
    foreach r in array array['anon','authenticated','service_role']
    loop
      if has_table_privilege(r,oid_tabla,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') then
        raise exception 'Privilegio inesperado: % sobre %',r,t;
      end if;
    end loop;
  end loop;

  if exists(select 1 from public.hila_configuracion where ventas_habilitadas)
     or exists(select 1 from public.salidas)
     or exists(select 1 from public.experiencias)
     or exists(select 1 from public.reservas)
     or exists(select 1 from public.detalle_reserva)
     or exists(select 1 from public.pagos)
     or exists(select 1 from public.participantes)
     or exists(select 1 from public.fichas_salud)
     or exists(select 1 from public.contactos_emergencia) then
     raise exception 'La base de lanzamiento debe estar vacia y cerrada';
  end if;
end $seguridad$;

commit;

select 'HILA PROD: base instalada; ventas cerradas' as resultado,
       (select ambiente from public.hila_configuracion) as ambiente,
       (select ventas_habilitadas from public.hila_configuracion) as ventas_habilitadas,
       (select count(*) from public.reservas) as reservas,
       (select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace
          where n.nspname='public' and c.relname in ('experiencias','salidas','reservas','detalle_reserva','pagos','participantes','fichas_salud','contactos_emergencia','hila_configuracion') and c.relrowsecurity) as tablas_rls;
