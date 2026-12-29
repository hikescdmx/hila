-- HILA QA: primer reembolso completo; una sola intención por orden.
-- No modifica reservas, participantes, inventario, correos o pagos originales.
-- Instala exclusivamente los controles de BD; no llama al proveedor.
begin;
select public.hila_checkout_qa_bloquear();

create table if not exists public.hila_reembolsos_qa (
 solicitud_id uuid primary key references public.hila_cancelaciones_qa(id),
 reserva_id uuid not null unique references public.reservas(id),
 orden_id text not null unique check(orden_id ~ '^ORDTST[A-Z0-9]{1,64}$'),
 importe_centavos integer not null check(importe_centavos>0),
 operador uuid not null,
 estado text not null default 'solicitado' check(estado in ('solicitado','revision','confirmado')),
 creado_en timestamptz not null default now(),
 confirmado_en timestamptz,
 referencia_reembolso text unique,
 check((estado='confirmado')=(confirmado_en is not null and referencia_reembolso is not null))
);
alter table public.hila_reembolsos_qa enable row level security;
revoke all on public.hila_reembolsos_qa from public,anon,authenticated,service_role;

-- El Edge consulta primero y reclama el único envío solo después de verificar la orden.
-- Una reserva se bloquea para nuevos envíos desde el registro de intención.
create or replace function public.hila_manager_reembolso_preparar_qa(p_id uuid,p_accion text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid; c public.hila_cancelaciones_qa; f public.hila_reembolsos_qa; r public.reservas; q jsonb; orden text;
 ss uuid[]; nn integer[]; fallo jsonb:=jsonb_build_object('ok',false,'ambiente','prueba');
begin
 u:=public.hila_manager_autorizar_qa();
 if p_accion is null or p_accion not in ('consultar','iniciar') then return fallo||jsonb_build_object('error','Acción inválida.'); end if;
 select * into c from public.hila_cancelaciones_qa where id=p_id;
 if c.id is null then return fallo||jsonb_build_object('error','Solicitud no encontrada.'); end if;
 perform pg_advisory_xact_lock(hashtextextended(c.reserva_id::text,180018));
 select * into c from public.hila_cancelaciones_qa where id=p_id;
 select * into f from public.hila_reembolsos_qa where reserva_id=c.reserva_id;
 if f.solicitud_id is not null then
  if f.solicitud_id<>p_id then return fallo||jsonb_build_object('error','Esta reserva ya tiene un intento de reembolso QA.'); end if;
  return jsonb_build_object('ok',true,'ambiente','prueba','solicitud_id',p_id,'reserva_id',f.reserva_id,'orden_id',f.orden_id,
   'importe_centavos',f.importe_centavos,'estado',f.estado,'enviar',false);
 end if;
 r:=public.hila_cancelacion_reserva_qa(c.reserva_id);
 if r.id is null or c.estado<>'pendiente_revision' or c.estimacion->>'politica' is distinct from 'HILA-QA-v3'
 or c.solicitud->>'solucion' is distinct from 'reembolso'
 or (c.estimacion->>'total_estimado_centavos')::integer is distinct from r.total_centavos
 then return fallo||jsonb_build_object('error','Solo se admite una solicitud vigente QA v3 por el total de la reserva.'); end if;
 select array_agg(v::uuid order by v::uuid) into ss from jsonb_array_elements_text(c.solicitud->'salidas') v;
 select array_agg(v::integer order by v::integer) into nn from jsonb_array_elements_text(c.solicitud->'numeros') v;
 if cardinality(ss) is distinct from (select count(*)::integer from public.detalle_reserva where reserva_id=r.id)
 or cardinality(nn) is distinct from r.cantidad then return fallo||jsonb_build_object('error','Esta primera prueba requiere todas las salidas y todos los participantes.'); end if;
 q:=public.hila_cancelacion_calcular_auto_qa(r.id,ss,nn,c.solicitud->>'motivo','reembolso',(c.solicitud->>'fecha_aviso')::date);
 if q->>'ok' is distinct from 'true' or (q->>'total_estimado_centavos')::integer is distinct from r.total_centavos
 then return fallo||jsonb_build_object('error','La estimación ya no coincide con la compra.'); end if;
 select i.orden_id into orden from public.intentos_checkout_qa i where i.id=r.id and i.confirmado_en is not null;
 if orden is null or orden !~ '^ORDTST[A-Z0-9]{1,64}$' then return fallo||jsonb_build_object('error','Orden de prueba no vinculada.'); end if;
 if p_accion='iniciar' then
  insert into public.hila_reembolsos_qa(solicitud_id,reserva_id,orden_id,importe_centavos,operador) values(p_id,r.id,orden,r.total_centavos,u);
 end if;
 return jsonb_build_object('ok',true,'ambiente','prueba','solicitud_id',p_id,'reserva_id',r.id,'orden_id',orden,'importe_centavos',r.total_centavos,
  'estado',case when p_accion='iniciar' then 'solicitado' else 'elegible' end,'enviar',p_accion='iniciar');
end $$;

-- Solo el backend privilegiado, tras consultar directamente a Mercado Pago, confirma.
-- Estado revisión permite reconsultar, pero no volver a enviar un POST.
create or replace function public.hila_reembolso_resultado_qa(p_id uuid,p_orden_id text,p_importe_centavos integer,p_estado text,p_referencia text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare f public.hila_reembolsos_qa; fallo jsonb:=jsonb_build_object('ok',false,'ambiente','prueba');
begin
 perform public.hila_checkout_qa_bloquear();
 if p_estado is null or p_estado not in ('revision','confirmado') or (p_estado='confirmado' and (p_referencia is null or p_referencia !~ '^REF[A-Z0-9]{1,80}$')) or (p_estado='revision' and p_referencia is not null)
 then return fallo||jsonb_build_object('error','Resultado inválido.'); end if;
 select * into f from public.hila_reembolsos_qa where solicitud_id=p_id for update;
 if f.solicitud_id is null or f.orden_id is distinct from p_orden_id or f.importe_centavos is distinct from p_importe_centavos then return fallo||jsonb_build_object('error','Resultado no vinculado.'); end if;
 if f.estado='confirmado' then
  if p_estado='confirmado' and f.referencia_reembolso is distinct from p_referencia then return fallo||jsonb_build_object('error','Referencia diferente.'); end if;
  return jsonb_build_object('ok',true,'ambiente','prueba','estado','confirmado');
 end if;
 update public.hila_reembolsos_qa set estado=p_estado,referencia_reembolso=p_referencia,confirmado_en=case when p_estado='confirmado' then now() else null end where solicitud_id=p_id;
 return jsonb_build_object('ok',true,'ambiente','prueba','estado',p_estado);
end $$;
revoke all on function public.hila_manager_reembolso_preparar_qa(uuid,text), public.hila_reembolso_resultado_qa(uuid,text,integer,text,text) from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_reembolso_preparar_qa(uuid,text) to authenticated;
grant execute on function public.hila_reembolso_resultado_qa(uuid,text,integer,text,text) to service_role;

create or replace function public.hila_manager_cancelacion_contexto_qa(p_reserva_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r public.reservas; salidas jsonb; personas jsonb; casos jsonb;
begin
 perform public.hila_manager_autorizar_qa();
 r:=public.hila_cancelacion_reserva_qa(p_reserva_id);
 if r.id is null then return jsonb_build_object('ok',false,'ambiente','prueba','error','Reserva QA no elegible.'); end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'nombre',e.nombre,'fecha',s.fecha_salida,'precio_centavos',d.precio_unitario_centavos) order by s.fecha_salida,s.id),'[]') into salidas
 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id join public.experiencias e on e.id=s.experiencia_id where d.reserva_id=r.id;
 select coalesce(jsonb_agg(jsonb_build_object('numero',p.numero,'estado',p.estado) order by p.numero),'[]') into personas
 from public.participantes p where p.reserva_id=r.id;
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'estado',c.estado,'creado_en',c.creado_en,'solicitud',c.solicitud,'estimacion',c.estimacion,'reembolso',(select jsonb_build_object('estado',f.estado,'importe_centavos',f.importe_centavos,'creado_en',f.creado_en,'confirmado_en',f.confirmado_en) from public.hila_reembolsos_qa f where f.solicitud_id=c.id)) order by c.creado_en desc),'[]') into casos
 from (select * from public.hila_cancelaciones_qa where reserva_id=r.id order by creado_en desc limit 20) c;
 return jsonb_build_object('ok',true,'ambiente','prueba','total_centavos',r.total_centavos,'fecha_pago',(r.pagada_en at time zone 'America/Mexico_City')::date,'hoy',(now() at time zone 'America/Mexico_City')::date,'salidas',salidas,'participantes',personas,'casos',casos);
end $$;


create or replace function public.hila_manager_descartar_cancelacion_qa(p_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid; rid uuid;
begin
 u:=public.hila_manager_autorizar_qa();
 select reserva_id into rid from public.hila_cancelaciones_qa where id=p_id;
 if rid is null then return jsonb_build_object('ok',false,'ambiente','prueba','error','Solicitud inexistente.'); end if;
 perform pg_advisory_xact_lock(hashtextextended(rid::text,180018));
 if exists(select 1 from public.hila_reembolsos_qa where solicitud_id=p_id) then return jsonb_build_object('ok',false,'ambiente','prueba','error','La solicitud ya tiene un intento de reembolso. No se puede descartar.'); end if;
 update public.hila_cancelaciones_qa set estado='descartada',descartada_en=now(),descartada_por=u where id=p_id and estado='pendiente_revision';
 return jsonb_build_object('ok',true,'ambiente','prueba');
end $$;


do $$ begin
 if has_table_privilege('authenticated','public.hila_reembolsos_qa','SELECT,INSERT,UPDATE,DELETE')
 or has_function_privilege('anon','public.hila_manager_reembolso_preparar_qa(uuid,text)','EXECUTE')
 or has_function_privilege('authenticated','public.hila_reembolso_resultado_qa(uuid,text,integer,text,text)','EXECUTE')
 or not has_function_privilege('service_role','public.hila_reembolso_resultado_qa(uuid,text,integer,text,text)','EXECUTE')
 then raise exception 'Permisos de reembolso QA inesperados'; end if;
 begin perform public.hila_manager_reembolso_preparar_qa(null,'consultar'); raise exception 'Acceso sin usuario'; exception when insufficient_privilege then null; end;
 perform public.hila_checkout_qa_bloquear();
end $$;
commit;
select 'Control de reembolsos completos QA instalado. Sin llamadas a Mercado Pago ni liberación de cupos.' as resultado,
 (select count(*) from public.hila_reembolsos_qa) as intentos_reembolso,
 (select count(*) from public.salidas where venta_habilitada) as ventas_habilitadas;
