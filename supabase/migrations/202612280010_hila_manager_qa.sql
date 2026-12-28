-- HILA Manager v1: solo HILA-dev, lectura de datos ficticios.
-- Instalar después de 202612280009. No crea cuentas ni concede acceso a nadie.
begin;
select public.hila_checkout_qa_bloquear();
create table if not exists public.hila_manager_usuarios_qa (
 usuario_id uuid primary key references auth.users(id) on delete cascade,
 activo boolean not null default true,
 creado_en timestamptz not null default now()
);
create table if not exists public.hila_manager_auditoria_qa (
 id bigint generated always as identity primary key,
 usuario_id uuid not null,
 participante_id uuid not null,
 accion text not null check(accion in ('consultar','exportar')),
 creado_en timestamptz not null default now()
);
alter table public.hila_manager_usuarios_qa enable row level security;
alter table public.hila_manager_auditoria_qa enable row level security;
revoke all on public.hila_manager_usuarios_qa,public.hila_manager_auditoria_qa from public,anon,authenticated,service_role;

create or replace function public.hila_manager_autorizar_qa()
returns uuid language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();
begin
 if u is null or not exists(select 1 from public.hila_manager_usuarios_qa where usuario_id=u and activo)
 then raise exception using errcode='42501',message='Acceso administrativo no autorizado'; end if;
 perform public.hila_checkout_qa_bloquear();
 return u;
end $$;
revoke all on function public.hila_manager_autorizar_qa() from public,anon,authenticated,service_role;

create or replace function public.hila_manager_panel_qa()
returns jsonb language plpgsql security definer set search_path='' as $$
declare rows jsonb; stats jsonb;
begin
 perform public.hila_manager_autorizar_qa();
 with elegibles as (
   select r.id,r.cantidad,r.total_centavos,r.pagada_en from public.reservas r
   join public.intentos_checkout_qa i on i.id=r.id and i.confirmado_en is not null
   where r.es_prueba and r.estado='pagada'
   and exists(select 1 from public.pagos p where p.reserva_id=r.id and p.estado='aprobado' and p.verificado_en is not null and p.referencia_proveedor=i.orden_id and p.monto_centavos=r.total_centavos)
 ), recientes as (select * from elegibles order by pagada_en desc,id limit 100)
 select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'cantidad',r.cantidad,'total_centavos',r.total_centavos,'pagada_en',r.pagada_en,
  'experiencias',(select coalesce(jsonb_agg(jsonb_build_object('nombre',e.nombre,'fecha',s.fecha_salida) order by s.fecha_salida,e.nombre),'[]'::jsonb) from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id where d.reserva_id=r.id),
  'participantes',(select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'numero',p.numero,'estado',p.estado) order by p.numero),'[]'::jsonb) from public.participantes p where p.reserva_id=r.id),
  'correos_enviados',(select count(*) from public.correos_qa c where c.reserva_id=r.id and c.estado='enviado')
 ) order by r.pagada_en desc,r.id),'[]'::jsonb) into rows from recientes r;
 with elegibles as (
  select r.id,r.cantidad,r.total_centavos from public.reservas r join public.intentos_checkout_qa i on i.id=r.id and i.confirmado_en is not null
  where r.es_prueba and r.estado='pagada' and exists(select 1 from public.pagos p where p.reserva_id=r.id and p.estado='aprobado' and p.verificado_en is not null and p.referencia_proveedor=i.orden_id and p.monto_centavos=r.total_centavos)
 )
 select jsonb_build_object('reservas',count(*),'total_centavos',coalesce(sum(e.total_centavos),0),'lugares',coalesce(sum(e.cantidad),0),
 'completados',(select count(*) from public.participantes p join elegibles v on v.id=p.reserva_id where p.estado='completado')) into stats from elegibles e;
 return jsonb_build_object('ok',true,'ambiente','prueba','metricas',stats,'reservas',rows);
end $$;
revoke all on function public.hila_manager_panel_qa() from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_panel_qa() to authenticated;

create or replace function public.hila_manager_ficha_qa(p_participante_id uuid,p_accion text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid; ficha jsonb;
begin
 u:=public.hila_manager_autorizar_qa();
 if p_accion is null or p_accion not in ('consultar','exportar') then raise exception using errcode='22023',message='Acción inválida'; end if;
 select jsonb_build_object(
 'numero',p.numero,'nombre',p.nombre,'apellido',p.apellido,'correo',p.correo,'celular',p.celular,'mayor_de_edad',p.mayor_de_edad,'marketing',p.marketing,'fotos',p.fotos,'completado_en',p.completado_en,
 'seguro_gastos_medicos',f.seguro_gastos_medicos,'experiencia_previa',f.experiencia_previa,'condicion_fisica',f.condicion_fisica,'padecimientos_cirugias',f.padecimientos_cirugias,'alergias',f.alergias,'estatura_cm',f.estatura_cm,'peso_kg',f.peso_kg,'tipo_sangre',f.tipo_sangre,
 'contacto_emergencia',c.nombre,'telefono_emergencia',c.celular,'contacto_informado',c.contacto_informado,
 'aviso_version',p.aviso_version,'aviso_aceptado_en',p.aviso_aceptado_en,'consentimiento_version',f.consentimiento_version,'consentimiento_otorgado_en',f.consentimiento_otorgado_en
 ) into ficha
 from public.participantes p join public.reservas r on r.id=p.reserva_id
 join public.intentos_checkout_qa i on i.id=r.id and i.confirmado_en is not null
 join public.fichas_salud f on f.participante_id=p.id and f.consentimiento_revocado_en is null
 join public.contactos_emergencia c on c.participante_id=p.id
 where p.id=p_participante_id and p.estado='completado' and r.es_prueba and r.estado='pagada'
 and exists(select 1 from public.pagos pg where pg.reserva_id=r.id and pg.estado='aprobado' and pg.verificado_en is not null and pg.referencia_proveedor=i.orden_id and pg.monto_centavos=r.total_centavos);
 if ficha is null then return jsonb_build_object('ok',false,'ambiente','prueba'); end if;
 insert into public.hila_manager_auditoria_qa(usuario_id,participante_id,accion) values(u,p_participante_id,p_accion);
 return jsonb_build_object('ok',true,'ambiente','prueba','ficha',ficha);
end $$;
revoke all on function public.hila_manager_ficha_qa(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_ficha_qa(uuid,text) to authenticated;
do $$ begin
 if has_function_privilege('anon','public.hila_manager_panel_qa()','EXECUTE')
 or has_function_privilege('anon','public.hila_manager_ficha_qa(uuid,text)','EXECUTE')
 or has_table_privilege('authenticated','public.hila_manager_usuarios_qa','SELECT,INSERT,UPDATE,DELETE')
 or has_table_privilege('authenticated','public.hila_manager_auditoria_qa','SELECT,INSERT,UPDATE,DELETE')
 then raise exception 'Permisos administrativos inesperados'; end if;
 begin perform public.hila_manager_panel_qa(); raise exception 'Acceso sin usuario'; exception when insufficient_privilege then null; end;
end $$;
commit;
select 'HILA Manager QA instalado. Ninguna cuenta nueva autorizada automáticamente.' as resultado;
