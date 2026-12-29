
-- Auditoría integral previa a lanzamiento HILA (QA). Solo lectura.
-- No muestra identificadores, datos personales, secretos ni valores de credenciales.
-- No prueba el extremo externo de Mercado Pago/Resend; no habilita producción.
with
limites(dias,motivo,solucion,esperado) as (values
 (15,'cliente','reembolso',100),(14,'cliente','reembolso',50),(8,'cliente','reembolso',50),
 (7,'cliente','reembolso',0),(0,'cliente','reembolso',0),(-1,'cliente','reembolso',0),
 (15,'cliente','saldo',100),(14,'cliente','saldo',100),(8,'cliente','saldo',100),(7,'cliente','saldo',0),
 (0,'hila','reembolso',100),(0,'clima','reembolso',100),(0,'cambio_hila','reembolso',100)),
compras as materialized (
 select r.*, array(select d.salida_id from public.detalle_reserva d where d.reserva_id=r.id order by d.salida_id) ss,
 array(select p.numero from public.participantes p where p.reserva_id=r.id order by p.numero) nn
 from public.reservas r where (public.hila_cancelacion_reserva_qa(r.id)).id is not null
 and not exists(select 1 from public.hila_reembolsos_qa f where f.reserva_id=r.id)
),
cotizaciones as materialized (
 select r.id,r.total_centavos,cardinality(r.ss)*cardinality(r.nn) lugares,
 public.hila_cancelacion_calcular_auto_qa(r.id,r.ss,r.nn,'hila','reembolso',(r.pagada_en at time zone 'America/Mexico_City')::date) q
 from compras r
),
tempranas as materialized (
 select r.id,r.total_centavos,r.nn,
 public.hila_cancelacion_calcular_auto_qa(r.id,r.ss,r.nn,'cliente','reembolso',(r.pagada_en at time zone 'America/Mexico_City')::date) q,
 case when cardinality(r.nn)>1 then public.hila_cancelacion_calcular_auto_qa(r.id,r.ss,array[r.nn[1]],'cliente','reembolso',(r.pagada_en at time zone 'America/Mexico_City')::date) end parcial
 from compras r where not exists(select 1 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id
 where d.reserva_id=r.id and s.fecha_salida-(r.pagada_en at time zone 'America/Mexico_City')::date<15)
),
reembolsos as materialized (
 select f.*,c.estimacion,c.solicitud,c.reserva_id reserva_solicitud,r.estado estado_reserva,r.es_prueba,r.total_centavos,
 (select count(*) from public.hila_cupos_cancelados_qa k where k.solicitud_id=f.solicitud_id) cupos,
 (select count(*) from public.pagos p where p.reserva_id=f.reserva_id) pagos,
 (select count(*) from public.pagos p where p.reserva_id=f.reserva_id and p.referencia_proveedor=f.orden_id and p.monto_centavos=r.total_centavos and p.verificado_en is not null and p.estado=case when r.estado='reembolsada' and f.aplicado_en is not null then 'reembolsado' else 'aprobado' end) pago_valido
 from public.hila_reembolsos_qa f left join public.hila_cancelaciones_qa c on c.id=f.solicitud_id left join public.reservas r on r.id=f.reserva_id
),
catalogo as materialized (select * from public.hila_catalogo_datos_qa()),

tablas_esperadas(nombre) as (values ('experiencias'),
 ('salidas'),
 ('reservas'),
 ('detalle_reserva'),
 ('pagos'),
 ('participantes'),
 ('fichas_salud'),
 ('contactos_emergencia'),
 ('accesos_participante_qa'),
 ('intentos_checkout_qa'),
 ('correos_qa'),
 ('hila_manager_usuarios_qa'),
 ('hila_manager_auditoria_qa'),
 ('hila_plan_salidas_qa'),
 ('hila_plan_auditoria_qa'),
 ('hila_catalogo_publicaciones_qa'),
 ('hila_apartados_qa'),
 ('hila_checkout_dinamico_intentos_qa'),
 ('hila_correos_auto_control_qa'),
 ('hila_cancelaciones_qa'),
 ('hila_reembolsos_qa'),
 ('hila_cupos_cancelados_qa')),
tablas as (select nombre,to_regclass('public.'||nombre) oid from tablas_esperadas),
rpc_esperadas(firma,tipo) as (values
 ('public.hila_catalogo_dinamico_qa()','publica'),
 ('public.hila_cotizar_dinamico_qa(uuid[],integer)','publica'),
 ('public.hila_manager_panel_qa()','manager'),
 ('public.hila_manager_ficha_qa(uuid,text)','manager'),
 ('public.hila_manager_experiencias_qa()','manager'),
 ('public.hila_manager_guardar_salida_qa(uuid,integer,uuid,text,date,date,integer,integer,text)','manager'),
 ('public.hila_manager_publicaciones_qa()','manager'),
 ('public.hila_manager_publicar_plan_qa(uuid,integer)','manager'),
 ('public.hila_manager_apartar_qa(uuid,uuid[],integer)','manager'),
 ('public.hila_manager_liberar_apartado_qa(uuid)','manager'),
 ('public.hila_manager_apartados_qa()','manager'),
 ('public.hila_manager_cancelacion_contexto_qa(uuid)','manager'),
 ('public.hila_manager_cotizar_cancelacion_auto_qa(uuid,uuid[],integer[],text,text,date)','manager'),
 ('public.hila_manager_registrar_cancelacion_auto_qa(uuid,uuid,uuid[],integer[],text,text,date,integer,integer,date)','manager'),
 ('public.hila_manager_descartar_cancelacion_qa(uuid)','manager'),
 ('public.hila_manager_reembolso_preparar_qa(uuid,text)','manager'),
 ('public.hila_manager_aplicar_reembolso_qa(uuid)','manager'),
 ('public.hila_preparar_checkout_dinamico_qa(uuid,uuid[],integer)','backend'),
 ('public.hila_consultar_checkout_prueba(uuid)','backend'),
 ('public.hila_vincular_checkout_prueba(uuid,text,integer)','backend'),
 ('public.hila_confirmar_checkout_prueba(uuid,text,integer)','backend'),
 ('public.hila_liberar_checkout_dinamico_qa(uuid,text,integer,text)','backend'),
 ('public.hila_emitir_acceso_prueba(uuid)','backend'),
 ('public.hila_validar_acceso_prueba(text)','backend'),
 ('public.hila_completar_perfil_prueba(text,jsonb)','backend'),
 ('public.hila_preparar_correos_qa(uuid)','backend'),
 ('public.hila_reclamar_correo_qa(uuid)','backend'),
 ('public.hila_finalizar_correo_qa(uuid,boolean,text)','backend'),
 ('public.hila_correos_auto_siguiente_qa()','backend'),
 ('public.hila_checkout_reconciliar_tomar_qa()','backend'),
 ('public.hila_reembolso_datos_pago_qa(uuid,text,integer,integer,integer,text)','backend'),
 ('public.hila_reembolso_resultado_fin_qa(uuid,text,integer,text,text,integer)','backend')),
rpc as (select firma,tipo,to_regprocedure(firma) oid from rpc_esperadas),
rpc_hila as (
 select p.oid,p.proname,p.prosecdef,p.proconfig,p.prosrc from pg_proc p join pg_namespace n on n.oid=p.pronamespace
 where n.nspname='public' and left(p.proname,5)='hila_'
),
compras_confirmadas as materialized (
 select r.*,i.id as intento_id,i.orden_id,i.total_centavos importe_intento,i.cantidad cantidad_intento,i.confirmado_en
 from public.reservas r left join public.intentos_checkout_qa i on i.id=r.id
 where r.es_prueba and r.estado in ('pagada','reembolsada')
),
-- Los dos registros históricos son anteriores al checkout múltiple. Se revisan
-- por separado, sin inventar vínculos ni conceder acceso al flujo nuevo.
-- Una reserva sin intento que no coincida con el flujo histórico sigue siendo incidencia.
historial_sin_checkout as materialized (
 select r.id,
   r.estado='pagada' and r.pagada_en is not null
   and (r.creado_en at time zone 'America/Mexico_City')::date='2026-12-22'::date
   and r.cantidad=1 and r.total_centavos=100000 and r.subtotal_centavos=100000 and r.descuento_pct=0
   and r.correo_comprador='hila-qa@example.com'
   and (select count(*) from public.detalle_reserva d where d.reserva_id=r.id)=1
   and exists(select 1 from public.detalle_reserva d join public.salidas s on s.id=d.salida_id where d.reserva_id=r.id and s.experiencia_id='kay' and d.cantidad=1 and d.precio_unitario_centavos=100000)
   and (select count(*) from public.participantes p where p.reserva_id=r.id)=1
   and (select count(*) from public.pagos p where p.reserva_id=r.id)=1
   and exists(select 1 from public.pagos p where p.reserva_id=r.id and p.estado='aprobado' and p.verificado_en is not null and p.monto_centavos=r.total_centavos and p.referencia_proveedor ~ '^ORDTST[A-Z0-9]{1,64}$')
   as historial_valido
 from compras_confirmadas r where r.intento_id is null
),
correos_elegibles as materialized (
 select e.* from public.correos_qa e join public.intentos_checkout_qa i on i.id=e.reserva_id
 join public.reservas r on r.id=e.reserva_id join public.hila_correos_auto_control_qa c on c.singleton
 where i.confirmado_en>=c.activo_desde and r.es_prueba and r.estado='pagada'
 and not exists(select 1 from public.hila_reembolsos_qa f where f.reserva_id=r.id)
 and not exists(select 1 from public.hila_cupos_cancelados_qa k where k.reserva_id=r.id)
 and not exists(select 1 from public.participantes p where p.reserva_id=r.id and p.cancelado_qa)
),
tareas_esperadas(nombre) as (values ('hila-correos-auto-qa'),('hila-checkout-reconciliar-qa')),
tareas as (select e.nombre,(select count(*) from cron.job j where j.jobname=e.nombre and j.active) activas from tareas_esperadas e),

controles(n,control,comprobados,incidencias,nivel) as (
 select 1,'Aislamiento QA: ventas y reservas reales',1::bigint,(select count(*) from public.salidas where venta_habilitada)+(select count(*) from public.reservas where not es_prueba),'error'
 union all select 2,'Límites de la política de cancelación',count(*),count(*) filter(where public.hila_cancelacion_porcentaje_qa(dias,motivo,solucion) is distinct from esperado),'error' from limites
 union all select 3,'Cancelación HILA: 100% y cupos completos',count(*),count(*) filter(where q->>'ok' is distinct from 'true' or (q->>'total_estimado_centavos')::integer is distinct from total_centavos or (q->>'lugares_afectados')::integer is distinct from lugares or (q->>'comision_centavos')::integer is distinct from 0),'error' from cotizaciones
 union all select 4,'Cliente 15+ días: 100%, sin penalización',count(*),count(*) filter(where q->>'ok' is distinct from 'true' or (q->>'total_estimado_centavos')::integer is distinct from total_centavos or (q->>'comision_centavos')::integer is distinct from 0),'error' from tempranas
 union all select 5,'Parcial 15+ días: importe neto de un participante',count(*),count(*) filter(where parcial->>'ok' is distinct from 'true' or (parcial->>'total_estimado_centavos')::bigint is distinct from (select sum((l->>'pagado_centavos')::bigint) from jsonb_array_elements(q->'lineas') l where (l->>'participante')::integer=nn[1])),'error' from tempranas where cardinality(nn)>1
 union all select 6,'Reembolsos: vínculo reserva, orden y único pago',count(*),count(*) filter(where es_prueba is distinct from true or reserva_solicitud is distinct from reserva_id or precio_reserva_centavos is distinct from total_centavos or (estimacion->>'total_estimado_centavos')::integer is distinct from importe_centavos or pagos<>1 or pago_valido<>1 or not exists(select 1 from public.intentos_checkout_qa i where i.id=reembolsos.reserva_id and i.orden_id=reembolsos.orden_id and i.confirmado_en is not null and i.total_centavos=reembolsos.total_centavos)),'error' from reembolsos
 union all select 7,'Confirmados: referencia, fecha e importe conciliados',count(*),count(*) filter(where referencia_reembolso is null or confirmado_en is null or reembolso_mp_centavos is null or transaccion_mp_id is null or (reembolso_mp_centavos<>importe_centavos and (tipo='parcial' or reembolso_mp_centavos is distinct from pagado_mp_centavos))),'error' from reembolsos where estado='confirmado'
 union all select 8,'Cupos recuperados: estado, cantidad y pago',count(*),count(*) filter(where estado<>'confirmado' or lugares_liberados is distinct from (estimacion->>'lugares_afectados')::integer or (tipo='total' and (estado_reserva<>'reembolsada' or cupos<>0)) or (tipo='parcial' and (estado_reserva not in ('pagada','reembolsada') or cupos<>lugares_liberados))),'error' from reembolsos where aplicado_en is not null
 union all select 9,'Cupos parciales: solo participantes y salidas seleccionados',count(*),count(*) filter(where f.solicitud_id is null or f.reserva_id<>k.reserva_id or f.tipo<>'parcial' or f.aplicado_en is null or not coalesce((f.solicitud->'salidas') ? k.salida_id::text,false) or not coalesce((f.solicitud->'numeros') @> jsonb_build_array(k.numero),false)),'error' from public.hila_cupos_cancelados_qa k left join reembolsos f on f.solicitud_id=k.solicitud_id
 union all select 10,'Participantes cancelados: registro de lugares y acceso bloqueado',count(*),count(*) filter(where (select count(*) from public.hila_cupos_cancelados_qa k where k.reserva_id=p.reserva_id and k.numero=p.numero)<>(select count(*) from public.detalle_reserva d where d.reserva_id=p.reserva_id) or public.hila_acceso_prueba_elegible(p.id) is distinct from false),'error' from public.participantes p where p.cancelado_qa
 union all select 11,'Lugares cancelados: participante solo se bloquea si no tiene experiencias activas',count(*),count(*) filter(where not exists(select 1 from public.participantes p where p.reserva_id=k.reserva_id and p.numero=k.numero and p.cancelado_qa=((select count(*) from public.hila_cupos_cancelados_qa k2 where k2.reserva_id=p.reserva_id and k2.numero=p.numero)=(select count(*) from public.detalle_reserva d where d.reserva_id=p.reserva_id)))),'error' from public.hila_cupos_cancelados_qa k
 union all select 12,'Inventario publicado: coincide con lugares pagados netos',count(*),count(*) filter(where c.reservados is distinct from (select coalesce(sum(d.cantidad),0) from public.detalle_reserva d join public.reservas r on r.id=d.reserva_id where d.salida_id=coalesce(pub.salida_base_id,c.salida_id) and r.es_prueba and r.estado='pagada')-(select count(*) from public.hila_cupos_cancelados_qa k join public.reservas r on r.id=k.reserva_id where k.salida_id=coalesce(pub.salida_base_id,c.salida_id) and r.es_prueba and r.estado='pagada') or c.reservados<0 or c.reservados>c.capacidad or c.disponibles<0 or c.reservados+c.disponibles>c.capacidad),'error'
 from catalogo c left join public.hila_catalogo_publicaciones_qa pub on pub.plan_id=c.salida_id
 union all select 13,'Reservas reembolsadas: devolución completa aplicada',count(*),count(*) filter(where not exists(select 1 from reembolsos f where f.reserva_id=r.id and f.tipo='total' and f.estado='confirmado' and f.aplicado_en is not null) and not ((select coalesce(sum(f.importe_centavos),0) from reembolsos f where f.reserva_id=r.id and f.tipo='parcial' and f.estado='confirmado' and f.aplicado_en is not null)=r.total_centavos and (select count(*) from public.hila_cupos_cancelados_qa k where k.reserva_id=r.id)=(select coalesce(sum(d.cantidad),0) from public.detalle_reserva d where d.reserva_id=r.id) and not exists(select 1 from public.participantes p where p.reserva_id=r.id and not p.cancelado_qa))),'error' from public.reservas r where r.es_prueba and r.estado='reembolsada'
 union all select 14,'Confirmados aún sin recuperar cupos',count(*),count(*) filter(where aplicado_en is null),'pendiente' from reembolsos where estado='confirmado'
 union all select 15,'Intentos enviados o en revisión',count(*),count(*) filter(where estado in ('solicitado','revision')),'pendiente' from reembolsos
 union all select 16,'Prevalidación y protección de RPC',1,case when to_regprocedure('public.hila_manager_reembolso_preparar_qa(uuid,text)') is null then 1 when (position('hila_sucesivo_base_qa' in pg_get_functiondef('public.hila_manager_reembolso_preparar_qa(uuid,text)'::regprocedure))=0 and position('hila_cupos_cancelados_qa' in pg_get_functiondef('public.hila_manager_reembolso_preparar_qa(uuid,text)'::regprocedure))=0) or has_function_privilege('anon','public.hila_manager_reembolso_preparar_qa(uuid,text)','EXECUTE') or has_function_privilege('authenticated','public.hila_reembolso_resultado_fin_qa(uuid,text,integer,text,text,integer)','EXECUTE') then 1 else 0 end,'error'
 union all select 17,'RLS habilitado en tablas HILA',count(*),count(*) filter(where oid is null or not exists(select 1 from pg_class cl where cl.oid=tablas.oid and cl.relrowsecurity)),'error' from tablas
 union all select 18,'Acceso directo de navegador a tablas o columnas',count(*),count(*) filter(where oid is null or has_table_privilege('anon',oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') or has_table_privilege('authenticated',oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') or has_any_column_privilege('anon',oid,'SELECT,INSERT,UPDATE,REFERENCES') or has_any_column_privilege('authenticated',oid,'SELECT,INSERT,UPDATE,REFERENCES')),'error' from tablas
 union all select 19,'RPC públicas: solo catálogo y cotización autorizados',count(*),count(*) filter(where has_function_privilege('anon',p.oid,'EXECUTE') and not exists(select 1 from rpc x where x.oid=p.oid and x.tipo='publica')),'error' from rpc_hila p
 union all select 20,'RPC autenticadas: solo operaciones públicas y Manager autorizadas',count(*),count(*) filter(where has_function_privilege('authenticated',p.oid,'EXECUTE') and not exists(select 1 from rpc x where x.oid=p.oid and x.tipo in ('publica','manager'))),'error' from rpc_hila p
 union all select 21,'RPC esperadas: existencia y rol correcto',count(*),count(*) filter(where oid is null or case tipo when 'publica' then not has_function_privilege('anon',oid,'EXECUTE') or not has_function_privilege('authenticated',oid,'EXECUTE') when 'manager' then not has_function_privilege('authenticated',oid,'EXECUTE') or has_function_privilege('anon',oid,'EXECUTE') when 'backend' then not has_function_privilege('service_role',oid,'EXECUTE') or has_function_privilege('anon',oid,'EXECUTE') or has_function_privilege('authenticated',oid,'EXECUTE') else true end),'error' from rpc
 union all select 22,'RPC de Manager: verificación explícita de autorización',count(*),count(*) filter(where x.oid is null or p.prosecdef is distinct from true or position('hila_manager_autorizar_qa' in coalesce(p.prosrc,''))=0),'error' from rpc x left join rpc_hila p on p.oid=x.oid where x.tipo='manager'
 union all select 23,'RPC expuestas con privilegios: search_path fijado',count(*),count(*) filter(where not exists(select 1 from unnest(p.proconfig) cfg where cfg in ('search_path=','search_path=""'))),'error' from rpc_hila p where p.prosecdef and (has_function_privilege('anon',p.oid,'EXECUTE') or has_function_privilege('authenticated',p.oid,'EXECUTE') or has_function_privilege('service_role',p.oid,'EXECUTE'))
 union all select 24,'Manager: al menos un usuario permitido',1,case when exists(select 1 from public.hila_manager_usuarios_qa where activo) then 0 else 1 end,'error'
 union all select 25,'Compras confirmadas: orden QA, importe y cantidad',count(*),count(*) filter(where confirmado_en is null or orden_id is null or orden_id !~ '^ORDTST[A-Z0-9]{1,64}$' or importe_intento is distinct from total_centavos or cantidad_intento is distinct from cantidad or pagada_en is null),'error' from compras_confirmadas where intento_id is not null
 union all select 26,'Compras confirmadas: un pago verificado y conciliado',count(*),count(*) filter(where (select count(*) from public.pagos p where p.reserva_id=r.id)<>1 or not exists(select 1 from public.pagos p where p.reserva_id=r.id and p.referencia_proveedor=r.orden_id and p.monto_centavos=r.total_centavos and p.verificado_en is not null and p.estado=case when r.estado='reembolsada' then 'reembolsado' else 'aprobado' end)),'error' from compras_confirmadas r where r.intento_id is not null
 union all select 27,'Compras confirmadas: detalle y participantes completos',count(*),count(*) filter(where (select count(*) from public.participantes p where p.reserva_id=r.id)<>r.cantidad or (select count(*) from public.detalle_reserva d where d.reserva_id=r.id) not between 1 and 4 or (select coalesce(sum(d.precio_unitario_centavos::bigint*d.cantidad),0) from public.detalle_reserva d where d.reserva_id=r.id) is distinct from r.subtotal_centavos::bigint),'error' from compras_confirmadas r
 union all select 28,'Confirmaciones de checkout: sin reservas desaparecidas',count(*),count(*) filter(where not exists(select 1 from public.reservas r where r.id=i.id and r.es_prueba and r.estado in ('pagada','reembolsada'))),'error' from public.intentos_checkout_qa i where i.confirmado_en is not null
 union all select 29,'Participantes activos registrados: ficha y contacto disponibles',count(*),count(*) filter(where p.aviso_aceptado_en is null or not exists(select 1 from public.fichas_salud f where f.participante_id=p.id and f.consentimiento_otorgado_en is not null and f.consentimiento_revocado_en is null) or not exists(select 1 from public.contactos_emergencia c where c.participante_id=p.id and c.contacto_informado)),'error' from public.participantes p join public.reservas r on r.id=p.reserva_id where p.estado='completado' and not p.cancelado_qa and r.es_prueba and r.estado='pagada'
 union all select 30,'Acceso de registro bloqueado si cancelado o completado',count(*),count(*) filter(where public.hila_acceso_prueba_elegible(p.id) is distinct from false),'error' from public.participantes p join public.reservas r on r.id=p.reserva_id where r.es_prueba and (p.cancelado_qa or p.estado='completado' or r.estado='reembolsada')
 union all select 31,'Tareas automáticas: exactamente una activa por proceso',count(*),count(*) filter(where activas<>1),'error' from tareas
 union all select 32,'Checkout QA: intentos sin orden (más de 15 minutos)',count(*),count(*) filter(where i.orden_id is null and i.creado_en<now()-interval '15 minutes'),'pendiente' from public.intentos_checkout_qa i join public.hila_checkout_dinamico_intentos_qa d on d.id=i.id where i.confirmado_en is null and d.liberado_en is null
 union all select 33,'Checkout QA: órdenes no conciliadas (más de 15 minutos)',count(*),count(*) filter(where i.orden_id is not null and coalesce(d.orden_vinculada_en,i.creado_en)<now()-interval '15 minutes'),'pendiente' from public.intentos_checkout_qa i join public.hila_checkout_dinamico_intentos_qa d on d.id=i.id where i.confirmado_en is null and d.liberado_en is null
 union all select 34,'Correos enviados: evidencia de aceptación del proveedor',count(*),count(*) filter(where proveedor_id is null or finalizado_en is null or reclamado_en is null),'error' from public.correos_qa where estado='enviado'
 union all select 35,'Correos automáticos elegibles pendientes o en revisión (más de 10 minutos)',count(*),count(*) filter(where estado in ('pendiente','enviando','revision') and creado_en<now()-interval '10 minutes'),'pendiente' from correos_elegibles
 union all select 36,'Saldo acumulado: no excede el precio original',count(*),count(*) filter(where coalesce((select sum(f.importe_centavos) from public.hila_reembolsos_qa f where f.reserva_id=r.id and f.estado='confirmado'),0)>r.total_centavos),'error' from compras_confirmadas r
 union all select 37,'Reembolsos: máximo una intención sin aplicar por orden',count(*),count(*) filter(where n>1),'error' from (select orden_id,count(*) n from public.hila_reembolsos_qa where aplicado_en is null group by orden_id) x
 union all select 38,'Historial sucesivo: lugares y saldo conciliados',count(*),count(*) filter(where public.hila_sucesivo_base_qa(r.id)->>'ok' is distinct from 'true'),'error' from compras_confirmadas r where r.estado='pagada' and exists(select 1 from public.hila_reembolsos_qa f where f.reserva_id=r.id and f.tipo='parcial' and f.aplicado_en is not null) and not exists(select 1 from public.hila_reembolsos_qa f join public.hila_cancelaciones_qa c on c.id=f.solicitud_id cross join lateral jsonb_array_elements(c.estimacion->'lineas') l where f.reserva_id=r.id and f.aplicado_en is not null and (l->>'porcentaje')::integer is distinct from 100)
 union all select 39,'Reservas QA sin checkout: validación histórica independiente',count(*),count(*) filter(where historial_valido is distinct from true),'error' from historial_sin_checkout

)
select n,control,comprobados,incidencias,
 case when incidencias>0 then case when nivel='pendiente' then 'PENDIENTE' else 'REVISAR' end when comprobados=0 then 'SIN MUESTRA' else 'OK' end resultado
from controles order by n;
