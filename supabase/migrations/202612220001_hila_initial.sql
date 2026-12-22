-- HILA / fase 2.1. Ejecutar UNA sola vez en un proyecto de desarrollo vacío.
-- No contiene credenciales, datos de clientes ni cobros reales.
-- Si alguna instrucción falla, la transacción se revierte completa.
begin;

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

-- Bloqueo inicial: ninguna tabla queda accesible desde el navegador, ni siquiera
-- con un usuario de Supabase Auth. No hay políticas permisivas por ahora.
do $$
declare t text;
begin
  foreach t in array array['experiencias','salidas','reservas','detalle_reserva','pagos','participantes']
  loop
    execute format('alter table public.%I enable row level security',t);
    execute format('revoke all on table public.%I from public, anon, authenticated, service_role',t);
    execute format('grant select, insert, update on table public.%I to service_role',t);
    -- service_role sólo se utilizará desde el backend seguro.
    if has_table_privilege('anon',format('public.%I',t),'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
       or has_table_privilege('authenticated',format('public.%I',t),'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') then
      raise exception 'Permisos de cliente inesperados: %',t;
    end if;
  end loop;
end $$;

-- Catálogo revisado desde el checkout de la rama feature/hila-booking-v2.
-- Precios en centavos de MXN, fechas aprobadas. Cupo de referencia: 20.
-- La venta permanece deshabilitada hasta validar disponibilidad real.
insert into public.experiencias (id,nombre,ubicacion,pagina,precio_centavos) values
  ('vf','Hike + vía ferrata','Mineral del Chico, Hidalgo','via-ferrata.html',580000),
  ('col','Nevado de Colima','Jalisco','nevado-de-colima.html',510000),
  ('rap','Rapel en Corral de Piedra','Amanalco, Edomex','rapel-corral-de-piedra.html',430000),
  ('kay','Kayak al amanecer','Xochimilco, CDMX','kayak-xochimilco.html',100000);

insert into public.salidas (experiencia_id,fecha_salida,fecha_regreso,capacidad) values
  ('vf','2027-04-02','2027-04-03',20),
  ('col','2027-04-09','2027-04-10',20),
  ('rap','2027-04-23','2027-04-24',20),
  ('kay','2027-05-01','2027-05-01',20);

commit;

-- Resultado para comprobar la instalación. Deben aparecer 4 filas,
-- venta_habilitada=false y los precios correctos en pesos.
select e.nombre,s.fecha_salida,s.fecha_regreso,
       e.precio_centavos::numeric / 100 as precio_mxn,s.capacidad,s.venta_habilitada
from public.experiencias e join public.salidas s on s.experiencia_id=e.id
order by s.fecha_salida;
