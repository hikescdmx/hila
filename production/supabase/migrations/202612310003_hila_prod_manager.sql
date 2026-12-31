-- HILA PROD 003 | Lecturas de Manager y catálogo. Sin acceso a datos reales
-- hasta que se instale el módulo comercial. No crea usuarios ni habilita ventas.
begin;
do $guard$
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and not ventas_habilitadas)
 or exists(select 1 from public.reservas) then raise exception 'Instalar solo con ventas cerradas y sin reservas'; end if;
end $guard$;

create function public.hila_manager_panel()
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
begin
 perform public.hila_manager_autorizar();
 -- No ocultar reservas reales con una pantalla de ceros. Esta versión inicial
 -- de lectura se sustituirá por el panel comercial antes de abrir checkout.
 if exists(select 1 from public.reservas) then raise exception 'El panel comercial todavía no está instalado'; end if;
 return jsonb_build_object('ok',true,'ambiente','produccion','reservas','[]'::jsonb,
 'metricas',jsonb_build_object('reservas',0,'total_centavos',0,'lugares',0,'completados',0));
end $fn$;

create function public.hila_manager_publicaciones()
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare datos jsonb;
begin
 perform public.hila_manager_autorizar();
 select coalesce(jsonb_agg(jsonb_build_object('plan_id',p.id,'salida_base_id',p.salida_base_id,'experiencia_id',s.experiencia_id,
 'fecha_salida',s.fecha_salida,'fecha_regreso',s.fecha_regreso,'precio_centavos',s.precio_centavos,'capacidad',s.capacidad,
 'estado_plan',s.estado_publicacion,'revision',s.revision_publicada,'reservados',public.hila_ocupacion(s.id),'apartados_checkout',0)
 order by s.fecha_salida,s.id),'[]'::jsonb) into datos
 from public.hila_plan_salidas p join public.salidas s on s.id=coalesce(p.salida_base_id,p.id);
 return jsonb_build_object('ok',true,'ambiente','produccion','publicaciones',datos);
end $fn$;

revoke all on function public.hila_manager_panel(),public.hila_manager_publicaciones() from public,anon,authenticated,service_role;
grant execute on function public.hila_manager_panel(),public.hila_manager_publicaciones() to authenticated;

do $verificar$
begin
 if has_function_privilege('anon','public.hila_manager_panel()','EXECUTE')
 or has_function_privilege('anon','public.hila_manager_publicaciones()','EXECUTE')
 or not has_function_privilege('authenticated','public.hila_manager_panel()','EXECUTE')
 or not has_function_privilege('authenticated','public.hila_manager_publicaciones()','EXECUTE')
 then raise exception 'Permisos incorrectos'; end if;
 -- Incluso un rol autenticado sin una identidad permitida debe fallar.
 begin
  perform public.hila_manager_panel();
  raise exception 'La lectura administrativa requiere un operador';
 exception when insufficient_privilege then null;
 end;
end $verificar$;
commit;
select 'HILA PROD: acceso administrativo preparado; ventas cerradas' as resultado,
 (select count(*) from public.hila_manager_usuarios where activo) as administradores,
 (select ventas_habilitadas from public.hila_configuracion where id) as ventas_habilitadas;
