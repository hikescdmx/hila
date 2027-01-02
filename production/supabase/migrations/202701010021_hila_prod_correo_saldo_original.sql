-- HILA PROD 021 | Notificaciones: repetir el código original de un saldo restituido.
-- Cambio de presentación, sin alterar ventas, saldos, vigencias, reservas ni reembolsos.
-- No reenvía correos históricos que ya fueron aceptados; tampoco escribe códigos en claro.
begin;
do $preflight$
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion')
 or to_regclass('public.hila_saldo_restituciones_prod') is null
 or to_regprocedure('public.hila_cancelacion_aplicar_fuentes_prod(uuid,text,integer,text)') is null
 or to_regprocedure('public.hila_cancelacion_correo_prod(uuid,text,text)') is null then
  raise exception 'Instalar 021 únicamente en Hila-prod con 020 instalada';
 end if;
end $preflight$;

-- El helper privado devuelve referencia/hash, nunca el código. Verifica la cadena
-- cancelación actual -> restitución -> aplicación consumida -> emisión original,
-- el vencimiento sin modificaciones, y la misma identidad de correo.
create or replace function public.hila_saldo_codigo_restituido_interno_prod(p_id uuid,p_destinatario text)
returns jsonb language sql stable set search_path='' as $fn$
 select coalesce((
  select jsonb_build_object(
   'saldo_original_cancelacion_id',s.cancelacion_id,
   'saldo_original_codigo_hash',encode(s.codigo_hash,'hex'))
  from public.hila_cancelaciones_prod c
  join public.reservas actual on actual.id=c.reserva_id
  join public.hila_saldo_restituciones_prod t on t.cancelacion_id=c.id
  join public.hila_saldo_aplicaciones_prod a on a.intento_id=t.intento_id
  join public.hila_checkout_intentos i on i.id=a.intento_id and i.reserva_id=c.reserva_id
  join public.hila_saldos_prod s on s.id=a.saldo_id
  join public.hila_cancelaciones_prod origen on origen.id=s.cancelacion_id
  join public.reservas original on original.id=origen.reserva_id
  where c.id=p_id and c.estado='aplicado' and origen.estado='aplicado'
   and s.cancelacion_id<>c.id and a.estado='consumido' and i.estado='confirmado'
   and t.saldo_restituido_centavos>0 and t.vigencia_original=s.expira_en
   and s.expira_en>statement_timestamp()
   and p_destinatario is not null and p_destinatario ~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
   and lower(btrim(actual.correo_comprador))=lower(btrim(p_destinatario))
   and lower(btrim(original.correo_comprador))=lower(btrim(p_destinatario))
 ),'{}'::jsonb);
$fn$;
revoke all on function public.hila_saldo_codigo_restituido_interno_prod(uuid,text) from public,anon,authenticated,service_role;

create or replace function public.hila_cancelacion_correo_prod(p_id uuid,p_accion text,p_proveedor text)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare c public.hila_cancelaciones_prod%rowtype; destinatario text; s public.hila_saldos_prod%rowtype; t public.hila_saldo_restituciones_prod%rowtype;
begin
 select * into c from public.hila_cancelaciones_prod where id=p_id and estado='aplicado' for update;
 if not found then return jsonb_build_object('ok',false); end if;
 select * into s from public.hila_saldos_prod where cancelacion_id=c.id;
 select * into t from public.hila_saldo_restituciones_prod where cancelacion_id=c.id;
 if p_accion='reclamar' and (c.correo_estado='pendiente' or
 (s.id is not null and c.correo_estado in ('revision','enviando') and c.correo_ultimo_intento<clock_timestamp()-interval '5 minutes')) and exists(select 1 from public.hila_configuracion where id and correos_habilitados) then
 select correo_comprador into destinatario from public.reservas where id=c.reserva_id;
 if destinatario is null or destinatario !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then update public.hila_cancelaciones_prod set correo_estado='revision' where id=c.id; return jsonb_build_object('ok',true,'ambiente','produccion','correo_estado','revision'); end if;
 update public.hila_cancelaciones_prod set correo_estado='enviando',correo_ultimo_intento=clock_timestamp() where id=c.id;
 return jsonb_build_object('ok',true,'ambiente','produccion','correo_estado','enviando','enviar',true,'destinatario',destinatario,'importe_centavos',c.importe_centavos,'importe_mp_centavos',c.importe_mp_centavos,'orden_id',c.orden_id,'lugares',(c.estimacion->>'lugares_afectados')::integer,
 'saldo_nuevo_centavos',coalesce(s.importe_centavos,0),'saldo_expira_en',s.expira_en,'saldo_codigo_hash',encode(s.codigo_hash,'hex'),
 'saldo_restituido_centavos',coalesce(t.saldo_restituido_centavos,0),'saldo_vencido_centavos',coalesce(t.saldo_vencido_centavos,0),
 'saldo_vigencia_original',t.vigencia_original)
 || case when coalesce(t.saldo_restituido_centavos,0)>0 then public.hila_saldo_codigo_restituido_interno_prod(c.id,destinatario) else '{}'::jsonb end;
 elsif p_accion='finalizar' and c.correo_estado='enviando' then
 update public.hila_cancelaciones_prod set correo_estado=case when p_proveedor ~ '^[A-Za-z0-9_-]{1,100}$' then 'aceptado' else 'revision' end,correo_proveedor=case when p_proveedor ~ '^[A-Za-z0-9_-]{1,100}$' then p_proveedor else null end where id=c.id returning * into c;
 end if;
 return jsonb_build_object('ok',true,'ambiente','produccion','correo_estado',c.correo_estado);
end $fn$;

-- La función de correo ya era privada; reafirmar los permisos exactos.
revoke all on function public.hila_cancelacion_correo_prod(uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.hila_cancelacion_correo_prod(uuid,text,text) to service_role;

-- Pruebas sin pagos, emisiones, notificaciones ni cambios en filas comerciales.
-- Si ya hay una restitución vigente, verificar su enlace real (sin mostrarlo)
-- y denegar un correo diferente. Si no existe, la prueba negativa sigue activa.
do $regresion$
declare f record; q jsonb;
begin
 if has_function_privilege('anon','public.hila_saldo_codigo_restituido_interno_prod(uuid,text)','EXECUTE')
 or has_function_privilege('authenticated','public.hila_saldo_codigo_restituido_interno_prod(uuid,text)','EXECUTE')
 or has_function_privilege('service_role','public.hila_saldo_codigo_restituido_interno_prod(uuid,text)','EXECUTE')
 or has_function_privilege('anon','public.hila_cancelacion_correo_prod(uuid,text,text)','EXECUTE')
 or has_function_privilege('authenticated','public.hila_cancelacion_correo_prod(uuid,text,text)','EXECUTE')
 or not has_function_privilege('service_role','public.hila_cancelacion_correo_prod(uuid,text,text)','EXECUTE') then
  raise exception 'Permisos inesperados';
 end if;
 if public.hila_saldo_codigo_restituido_interno_prod(null,'qa@example.invalid')<>'{}'::jsonb then
  raise exception 'Referencia inexistente autorizada';
 end if;
 select c.id, r.correo_comprador as correo, s.cancelacion_id as origen, encode(s.codigo_hash,'hex') as hash_esperado
 into f
 from public.hila_saldo_restituciones_prod t
 join public.hila_cancelaciones_prod c on c.id=t.cancelacion_id
 join public.reservas r on r.id=c.reserva_id
 join public.hila_saldo_aplicaciones_prod a on a.intento_id=t.intento_id
 join public.hila_saldos_prod s on s.id=a.saldo_id
 join public.hila_cancelaciones_prod co on co.id=s.cancelacion_id
 join public.reservas ro on ro.id=co.reserva_id
 where t.saldo_restituido_centavos>0 and s.expira_en>statement_timestamp()
 and lower(btrim(r.correo_comprador))=lower(btrim(ro.correo_comprador))
 and c.estado='aplicado' and co.estado='aplicado'
 order by c.aplicado_en desc limit 1;
 if found then
  q:=public.hila_saldo_codigo_restituido_interno_prod(f.id,f.correo);
  if q->>'saldo_original_cancelacion_id' is distinct from f.origen::text
  or q->>'saldo_original_codigo_hash' is distinct from f.hash_esperado then
   raise exception 'Referencia del saldo original no concilia';
  end if;
  if public.hila_saldo_codigo_restituido_interno_prod(f.id,'incorrecto+'||gen_random_uuid()::text||'@example.invalid')<>'{}'::jsonb then
   raise exception 'Correo ajeno autorizado';
  end if;
 end if;
end $regresion$;
commit;
select 'HILA PROD: correo de saldo original instalado' as resultado,
 (select ventas_habilitadas from public.hila_configuracion where id) as ventas_habilitadas,
 (select saldos_habilitados from public.hila_configuracion where id) as saldos_habilitados;
