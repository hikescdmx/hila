-- HILA PROD 015 | Fundación privada de saldo HILA.
-- No emite saldos, no modifica reservas/ventas/reembolsos, no publica RPC.
-- La integración de la emisión, checkout y conciliación requiere otra migración.
begin;
do $preflight$
begin
 if not exists(select 1 from public.hila_configuracion where id and ambiente='produccion' and not ventas_habilitadas)
 or to_regclass('public.hila_cancelaciones_prod') is null
 or to_regclass('public.hila_checkout_intentos') is null
 or to_regprocedure('public.hila_cancelacion_paso_prod(jsonb,uuid[],integer[],text,date,text)') is null then
  raise exception 'Instalar 015 solo en Hila-prod con 014 y ventas cerradas';
 end if;
end $preflight$;

-- Importes en centavos. El código se conserva exclusivamente como hash.
-- Un saldo corresponde a una cancelación, y conserva la vigencia original.
create table public.hila_saldos_prod(
 id uuid primary key default gen_random_uuid(),
 cancelacion_id uuid not null unique references public.hila_cancelaciones_prod(id),
 codigo_hash bytea not null unique check(octet_length(codigo_hash)=32),
 importe_centavos integer not null check(importe_centavos>0),
 emitido_en timestamptz not null,
 expira_en timestamptz not null check(expira_en>emitido_en),
 check(expira_en=((emitido_en at time zone 'America/Mexico_City')+interval '6 months') at time zone 'America/Mexico_City')
);
-- Una aplicación por intento: reintentos no consumen dos veces.
-- Una retención pendiente NO vence automáticamente: primero se concilia una orden.
create table public.hila_saldo_aplicaciones_prod(
 intento_id uuid primary key references public.hila_checkout_intentos(id),
 saldo_id uuid not null references public.hila_saldos_prod(id),
 importe_centavos integer not null check(importe_centavos>0),
 estado text not null default 'retenido' check(estado in ('retenido','consumido','liberado')),
 creado_en timestamptz not null default clock_timestamp(),
 finalizado_en timestamptz,
 check((estado='retenido')=(finalizado_en is null))
);
create index hila_saldo_aplicaciones_saldo on public.hila_saldo_aplicaciones_prod(saldo_id,estado);
alter table public.hila_saldos_prod enable row level security;
alter table public.hila_saldo_aplicaciones_prod enable row level security;
revoke all on public.hila_saldos_prod,public.hila_saldo_aplicaciones_prod from public,anon,authenticated,service_role;

-- Sólo funciones internas propietarias. Sin permisos de ejecución externos.
create function public.hila_saldo_importe_disponible_interno_prod(p_saldo_id uuid)
returns bigint language sql stable set search_path='' as $fn$
 select case when s.expira_en>statement_timestamp() then s.importe_centavos-coalesce(sum(a.importe_centavos) filter(where a.estado in('retenido','consumido')),0) else 0 end
 from public.hila_saldos_prod s left join public.hila_saldo_aplicaciones_prod a on a.saldo_id=s.id where s.id=p_saldo_id
 group by s.id,s.importe_centavos,s.expira_en;
$fn$;

-- Futuro orquestador de emisión: no hay llamada activa en 015.
-- Sólo se puede emitir a partir de una cancelación aplicada sin envío de dinero.
create function public.hila_saldo_emitir_interno_prod(p_cancelacion_id uuid)
returns jsonb language plpgsql volatile set search_path='' as $fn$
declare c public.hila_cancelaciones_prod%rowtype; s public.hila_saldos_prod%rowtype; tok text; ahora timestamptz;
begin
 select * into c from public.hila_cancelaciones_prod where id=p_cancelacion_id for update;
 if not found or c.estado<>'aplicado' or c.solicitud->>'solucion' is distinct from 'saldo'
 or c.importe_centavos<=0 or c.importe_mp_centavos is distinct from 0 or c.referencia_reembolso is not null then
  raise exception 'Cancelacion no elegible para saldo';
 end if;
 select * into s from public.hila_saldos_prod where cancelacion_id=c.id;
 if found then
  -- No volver a retornar o generar otro código automáticamente.
  return jsonb_build_object('ok',true,'saldo_id',s.id,'importe_centavos',s.importe_centavos,'expira_en',s.expira_en,'ya_emitido',true);
 end if;
 tok:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','');
 ahora:=clock_timestamp();
 insert into public.hila_saldos_prod(cancelacion_id,codigo_hash,importe_centavos,emitido_en,expira_en)
 values(c.id,sha256(convert_to(tok,'UTF8')),c.importe_centavos,ahora,((ahora at time zone 'America/Mexico_City')+interval '6 months') at time zone 'America/Mexico_City') returning * into s;
 return jsonb_build_object('ok',true,'saldo_id',s.id,'codigo',tok,'importe_centavos',s.importe_centavos,'expira_en',s.expira_en,'ya_emitido',false);
end $fn$;

-- Retención atómica de centavos, sólo por código y comprador original.
-- El checkout futuro deberá llamar a este helper dentro de su propia transacción.
create function public.hila_saldo_retener_interno_prod(p_intento_id uuid,p_codigo text,p_importe_centavos integer)
returns jsonb language plpgsql volatile set search_path='' as $fn$
declare s public.hila_saldos_prod%rowtype; i public.hila_checkout_intentos%rowtype; a public.hila_saldo_aplicaciones_prod%rowtype; origen text; destino text; total integer; disponible bigint;
begin
 if p_codigo is null or p_codigo !~ '^[a-f0-9]{64}$' or p_importe_centavos is null or p_importe_centavos<=0 then return jsonb_build_object('ok',false,'error','Saldo no disponible.'); end if;
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Saldo requiere READ COMMITTED'; end if;
 -- Orden global de bloqueo: intento antes del saldo. La misma fila de saldo serializa usos simultáneos.
 select * into i from public.hila_checkout_intentos where id=p_intento_id for update;
 if not found then return jsonb_build_object('ok',false,'error','Saldo no disponible.'); end if;
 select * into s from public.hila_saldos_prod where codigo_hash=sha256(convert_to(p_codigo,'UTF8')) for update;
 if not found then return jsonb_build_object('ok',false,'error','Saldo no disponible.'); end if;
 select lower(btrim(r.correo_comprador)) into origen from public.reservas r join public.hila_cancelaciones_prod c on c.reserva_id=r.id where c.id=s.cancelacion_id;
 select lower(btrim(correo_comprador)),total_centavos into destino,total from public.reservas where id=i.reserva_id;
 if origen is null or destino is distinct from origen or p_importe_centavos>total then return jsonb_build_object('ok',false,'error','Saldo no disponible.'); end if;
 select * into a from public.hila_saldo_aplicaciones_prod where intento_id=i.id;
 if found then
  if a.saldo_id=s.id and a.importe_centavos=p_importe_centavos and a.estado in ('retenido','consumido') then
   return jsonb_build_object('ok',true,'importe_centavos',a.importe_centavos,'estado',a.estado,'reintento',true);
  end if;
  return jsonb_build_object('ok',false,'error','Saldo no disponible.');
 end if;
 if i.estado<>'preparado' or i.orden_id is not null or s.expira_en<=clock_timestamp() then return jsonb_build_object('ok',false,'error','Saldo no disponible.'); end if;
 select s.importe_centavos-coalesce(sum(importe_centavos) filter(where estado in ('retenido','consumido')),0) into disponible from public.hila_saldo_aplicaciones_prod where saldo_id=s.id;
 if disponible<p_importe_centavos then return jsonb_build_object('ok',false,'error','Saldo no disponible.'); end if;
 insert into public.hila_saldo_aplicaciones_prod(intento_id,saldo_id,importe_centavos) values(i.id,s.id,p_importe_centavos);
 return jsonb_build_object('ok',true,'importe_centavos',p_importe_centavos,'estado','retenido','reintento',false);
end $fn$;

-- El orquestador futuro debe confirmar/liberar el intento tras conciliación.
-- No existe una liberación por reloj que pueda duplicar un pago tardío.
create function public.hila_saldo_finalizar_interno_prod(p_intento_id uuid,p_estado text)
returns jsonb language plpgsql volatile set search_path='' as $fn$
declare i public.hila_checkout_intentos%rowtype; a public.hila_saldo_aplicaciones_prod%rowtype;
begin
 if p_estado is null or p_estado not in ('consumido','liberado') then raise exception 'Estado invalido'; end if;
 select * into i from public.hila_checkout_intentos where id=p_intento_id for update;
 if not found then raise exception 'Intento inexistente'; end if;
 select * into a from public.hila_saldo_aplicaciones_prod where intento_id=i.id;
 if not found then return jsonb_build_object('ok',true,'sin_saldo',true); end if;
 perform 1 from public.hila_saldos_prod where id=a.saldo_id for update;
 select * into strict a from public.hila_saldo_aplicaciones_prod where intento_id=i.id for update;
 if a.estado=p_estado then return jsonb_build_object('ok',true,'estado',a.estado,'reintento',true); end if;
 if a.estado<>'retenido' or (p_estado='consumido' and i.estado<>'confirmado') or (p_estado='liberado' and i.estado<>'liberado') then raise exception 'Conciliar intento antes de finalizar saldo'; end if;
 update public.hila_saldo_aplicaciones_prod set estado=p_estado,finalizado_en=clock_timestamp() where intento_id=i.id;
 return jsonb_build_object('ok',true,'estado',p_estado,'importe_centavos',a.importe_centavos);
end $fn$;

revoke all on function public.hila_saldo_importe_disponible_interno_prod(uuid),public.hila_saldo_emitir_interno_prod(uuid),public.hila_saldo_retener_interno_prod(uuid,text,integer),public.hila_saldo_finalizar_interno_prod(uuid,text) from public,anon,authenticated,service_role;

-- Únicamente comprobaciones estructurales: no usa clientes ni cancela reservas.
do $regresion$
declare rol text; fn text; t text;
begin
 foreach rol in array array['anon','authenticated','service_role'] loop
  foreach fn in array array['public.hila_saldo_importe_disponible_interno_prod(uuid)','public.hila_saldo_emitir_interno_prod(uuid)','public.hila_saldo_retener_interno_prod(uuid,text,integer)','public.hila_saldo_finalizar_interno_prod(uuid,text)'] loop
   if has_function_privilege(rol,fn,'EXECUTE') then raise exception 'RPC de saldo expuesto'; end if;
  end loop;
  foreach t in array array['public.hila_saldos_prod','public.hila_saldo_aplicaciones_prod'] loop
   if has_table_privilege(rol,t,'SELECT,INSERT,UPDATE,DELETE') then raise exception 'Tabla de saldo expuesta'; end if;
  end loop;
 end loop;
 if exists(select 1 from public.hila_saldos_prod) or exists(select 1 from public.hila_saldo_aplicaciones_prod) then raise exception 'Saldo inesperado'; end if;
end $regresion$;
commit;
select 'HILA PROD: base privada de saldo instalada (sin activar)' as resultado, (select count(*) from public.hila_saldos_prod) as saldos_emitidos,(select count(*) from public.hila_saldo_aplicaciones_prod) as aplicaciones;
