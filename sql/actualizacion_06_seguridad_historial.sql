-- =====================================================================
--  LoteSmart · Actualización 06: seguridad, histórico de bajas,
--  reportes y validaciones.
--  NO borra datos. Ejecútalo en Supabase → SQL Editor → Run, DESPUÉS de
--  la instalación y de las actualizaciones 01 a 05. Se puede repetir.
--
--  IMPORTANTE
--  · Ejecútalo SIEMPRE AL FINAL. Si vuelves a correr una actualización
--    anterior (sobre todo la 02 o la 03), vuelve a correr esta.
--  · El histórico vive en el esquema "historial", que el script principal
--    no borra. Aun así, el script principal BORRA las demás tablas: no lo
--    ejecutes sobre datos reales.
--
--  Contenido
--   1. Columnas nuevas y permiso "costos.ver"
--   2. Firma de usuario (quién hizo cada cosa)
--   3. Reglas corregidas (caducados, cancelación, no encontrados)
--   4. Cuentas: solo se ligan con correo confirmado
--   5. Histórico de eliminaciones y restauración
--   6. Auditoría con antes / después, protegida
--   7. Altas y cambios: validaciones y control de edición simultánea
--   8. Costos y márgenes solo con permiso
--   9. Reporteador
--  10. Permisos de funciones y fotos
-- =====================================================================

do $$ begin
  if to_regclass('public.usuario') is null then
    raise exception 'Falta la instalación base de LoteSmart (y la actualización 03 de roles).';
  end if;
end $$;

-- =====================================================================
-- 1. COLUMNAS NUEVAS Y PERMISO
-- =====================================================================
alter table auditoria  add column if not exists auth_uid      uuid;
alter table auditoria  add column if not exists datos_antes   jsonb;
alter table auditoria  add column if not exists datos_despues jsonb;
alter table venta      add column if not exists usuario_uid   uuid;
alter table movimiento add column if not exists usuario_uid   uuid;
alter table lote       add column if not exists registrado_por varchar(120);
alter table lote       add column if not exists registrado_uid uuid;
alter table lote       add column if not exists actualizado_en timestamptz not null default now();
alter table producto   add column if not exists actualizado_en timestamptz not null default now();
alter table proveedor  add column if not exists actualizado_en timestamptz not null default now();
alter table cliente    add column if not exists actualizado_en timestamptz not null default now();

alter table auditoria drop constraint if exists ck_aud_accion;
alter table auditoria add constraint ck_aud_accion check (accion in
  ('ALTA','MODIFICACION','BAJA','REACTIVACION','CAMBIO_ESTADO','CANCELACION','ELIMINACION','RESTAURACION'));

-- Permiso para ver costos y márgenes. La asignación inicial (Administrador y
-- Almacén) solo se hace la primera vez, para respetar los cambios posteriores.
with nuevo as (
  insert into permiso (clave, descripcion, orden)
  values ('costos.ver', 'Ver costos de compra, márgenes y valor del inventario', 11)
  on conflict (clave) do nothing
  returning clave
)
insert into rol_permiso (id_rol, permiso)
select r.id_rol, n.clave from rol r cross join nuevo n where r.clave in ('ADMIN', 'ALMACEN')
on conflict do nothing;

-- =====================================================================
-- 2. FIRMA DE USUARIO
-- =====================================================================
create or replace function fn_usuario() returns text language plpgsql stable security definer set search_path = public as $$
declare v text; c jsonb := nullif(current_setting('request.jwt.claims', true), '')::jsonb;
begin
  -- Procesos automáticos (por ejemplo, marcar caducados) firman como "sistema".
  if coalesce(current_setting('lotesmart.sistema', true), '') = '1' then return 'sistema'; end if;
  if fn_uid() is not null and to_regclass('public.usuario') is not null then
    execute 'select nombre from usuario where auth_id = $1' into v using fn_uid();
  end if;
  return left(coalesce(v, nullif(c -> 'user_metadata' ->> 'nombre', ''), nullif(c ->> 'email', ''),
                       nullif(current_setting('app.usuario', true), ''), session_user::text), 120);
end $$;

create or replace function fn_firma_uid() returns uuid language sql stable as
$$ select case when coalesce(current_setting('lotesmart.sistema', true), '') = '1' then null else fn_uid() end $$;

alter table auditoria alter column auth_uid    set default fn_firma_uid();
alter table venta     alter column usuario_uid set default fn_firma_uid();

create or replace function fn_restaurando() returns boolean language sql stable as
$$ select coalesce(current_setting('lotesmart.restaurar', true), '') = '1' $$;

-- Nadie puede firmar con el nombre de otra persona.
create or replace function fn_validar_nombre(p_nombre text, p_id_usuario int) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if lower(trim(p_nombre)) in ('sistema', 'instalacion', 'web') then
    raise exception 'Ese nombre está reservado. Escribe tu nombre.' using errcode = 'P0001';
  end if;
  if exists (select 1 from usuario where lower(trim(nombre)) = lower(trim(p_nombre))
                and id_usuario is distinct from p_id_usuario) then
    raise exception 'Ya hay otro usuario con el nombre "%". Cada firma debe ser única.', trim(p_nombre) using errcode = 'P0001';
  end if;
end $$;

-- =====================================================================
-- 3. REGLAS CORREGIDAS
-- =====================================================================
create or replace function trg_mov_bi() returns trigger language plpgsql as $$
declare l lote%rowtype;
begin
  select * into l from lote where id_lote = new.id_lote;
  new.usuario     := fn_usuario();
  new.usuario_uid := fn_firma_uid();
  new.fecha       := now();
  new.motivo      := nullif(trim(new.motivo), '');

  if new.tipo in ('MERMA','AJUSTE_NEGATIVO','AJUSTE_POSITIVO') and new.motivo is null then
    raise exception 'Las mermas y ajustes requieren un motivo.' using errcode = 'P0001';
  end if;
  if new.tipo = 'VENTA' and (l.estado <> 'VIGENTE' or l.fecha_caducidad < fn_hoy()) then
    raise exception 'El lote % no se puede vender: está %.', l.codigo_lote, l.estado using errcode = 'P0001';
  end if;
  if new.tipo in ('VENTA','MERMA','AJUSTE_NEGATIVO') and new.cantidad > l.cantidad_disponible then
    raise exception 'El lote % solo tiene % unidades disponibles.', l.codigo_lote, l.cantidad_disponible using errcode = 'P0001';
  end if;
  if new.tipo in ('AJUSTE_POSITIVO','DEVOLUCION') and l.cantidad_disponible + new.cantidad > l.cantidad_inicial then
    raise exception 'El lote % no puede tener más de lo recibido (%).', l.codigo_lote, l.cantidad_inicial using errcode = 'P0001';
  end if;
  return new;
end $$;

create or replace function trg_lote_bi() returns trigger language plpgsql as $$
begin
  -- Restaurar desde el histórico conserva el lote tal como estaba.
  if fn_restaurando() then return new; end if;
  if coalesce(current_setting('lotesmart.seed', true), '') <> '1' then
    if new.fecha_caducidad <= fn_hoy() then
      raise exception 'La caducidad debe ser posterior a hoy (%).', to_char(fn_hoy(), 'DD/MM/YYYY') using errcode = 'P0001';
    end if;
  end if;
  if not exists (select 1 from producto where id_producto = new.id_producto and activo) then
    raise exception 'El producto está dado de baja; no puede recibir lotes nuevos.' using errcode = 'P0001';
  end if;
  if not exists (select 1 from proveedor where id_proveedor = new.id_proveedor and activo) then
    raise exception 'El proveedor está dado de baja; no puede entregar lotes.' using errcode = 'P0001';
  end if;
  new.codigo_lote := upper(trim(new.codigo_lote));
  new.cantidad_disponible := new.cantidad_inicial;
  new.motivo_bloqueo := null;
  new.estado := fn_estado_lote('VIGENTE', new.cantidad_disponible, new.fecha_caducidad);
  new.registrado_por := fn_usuario();
  new.registrado_uid := fn_firma_uid();
  return new;
end $$;

create or replace function trg_lote_bu() returns trigger language plpgsql as $$
declare v_con_mov boolean;
begin
  new.codigo_lote := upper(trim(new.codigo_lote));
  select exists (select 1 from movimiento where id_lote = old.id_lote) into v_con_mov;

  if (new.cantidad_inicial, new.costo_unitario, new.id_producto)
     is distinct from (old.cantidad_inicial, old.costo_unitario, old.id_producto) then
    if v_con_mov then
      raise exception 'El lote % ya tiene movimientos: cantidad, costo y producto ya no se pueden corregir. Use un ajuste.', old.codigo_lote using errcode = 'P0001';
    end if;
    if new.id_producto <> old.id_producto and not exists (select 1 from producto where id_producto = new.id_producto and activo) then
      raise exception 'El producto elegido está dado de baja.' using errcode = 'P0001';
    end if;
    new.cantidad_disponible := new.cantidad_inicial;  -- sin movimientos, disponible = recibido
  elsif new.cantidad_disponible <> old.cantidad_disponible and not fn_interno() then
    raise exception 'La existencia de un lote no se edita: solo cambia con ventas, mermas, ajustes o devoluciones.' using errcode = 'P0001';
  end if;

  if new.id_proveedor <> old.id_proveedor and not exists (select 1 from proveedor where id_proveedor = new.id_proveedor and activo) then
    raise exception 'El proveedor elegido está dado de baja.' using errcode = 'P0001';
  end if;

  -- Un lote que ya caducó y tuvo movimientos no puede "revivir" cambiando la fecha.
  if new.fecha_caducidad <> old.fecha_caducidad and v_con_mov
     and (old.fecha_caducidad < fn_hoy() or old.estado = 'CADUCADO') then
    raise exception 'El lote % ya caducó y tiene movimientos: su fecha de caducidad no se puede cambiar.', old.codigo_lote using errcode = 'P0001';
  end if;

  if new.fecha_caducidad <> old.fecha_caducidad and new.fecha_caducidad <= fn_hoy() and not fn_interno() then
    raise exception 'La nueva caducidad debe ser posterior a hoy.' using errcode = 'P0001';
  end if;

  if (new.estado <> old.estado or new.motivo_bloqueo is distinct from old.motivo_bloqueo) and not fn_interno() then
    raise exception 'El estado del lote no se cambia a mano: use bloquear / desbloquear.' using errcode = 'P0001';
  end if;

  -- Recalcula el estado si cambió algo que lo determina.
  if new.estado = old.estado then
    new.estado := fn_estado_lote(new.estado, new.cantidad_disponible, new.fecha_caducidad);
  end if;
  return new;
end $$;

-- El motivo del movimiento admite 200 caracteres, incluido el prefijo.
create or replace function venta_cancelar(p_id_venta bigint, p_motivo text, p_usuario text default null)
returns void language plpgsql security definer set search_path = public as $$
declare m record;
begin
  perform fn_set_usuario(p_usuario); perform fn_exigir('ventas.cancelar');
  perform 1 from venta where id_venta = p_id_venta for update;
  if not found then raise exception 'La venta no existe.' using errcode = 'P0001'; end if;
  update venta set estado = 'CANCELADA', motivo_cancelacion = left(trim(p_motivo), 200) where id_venta = p_id_venta;
  for m in select id_lote, cantidad, precio_unitario from movimiento
            where id_venta = p_id_venta and tipo = 'VENTA' order by id_lote loop
    insert into movimiento (id_lote, id_venta, tipo, cantidad, precio_unitario, motivo)
    values (m.id_lote, p_id_venta, 'DEVOLUCION', m.cantidad, m.precio_unitario, left('Cancelación: ' || trim(p_motivo), 200));
  end loop;
end $$;

-- El cambio automático a CADUCADO firma como "sistema".
create or replace function marcar_caducados() returns int
language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  perform fn_exigir(null);
  perform set_config('lotesmart.sistema', '1', true);
  perform set_config('lotesmart.interno', '1', true);
  update lote set estado = 'CADUCADO'
   where estado in ('VIGENTE','AGOTADO') and fecha_caducidad < fn_hoy();
  get diagnostics v_n = row_count;
  perform set_config('lotesmart.interno', '0', true);
  perform set_config('lotesmart.sistema', '0', true);
  return v_n;
end $$;

-- Baja, reactivación y bloqueo avisan si el registro no existe.
create or replace function producto_baja(p_id int, p_usuario text default null) returns void
language plpgsql security definer set search_path = public as $$
begin perform fn_set_usuario(p_usuario); perform fn_exigir('catalogo.editar');
  update producto set activo = false where id_producto = p_id;
  if not found then raise exception 'El producto no existe.' using errcode = 'P0001'; end if; end $$;
create or replace function producto_reactivar(p_id int, p_usuario text default null) returns void
language plpgsql security definer set search_path = public as $$
begin perform fn_set_usuario(p_usuario); perform fn_exigir('catalogo.editar');
  update producto set activo = true where id_producto = p_id;
  if not found then raise exception 'El producto no existe.' using errcode = 'P0001'; end if; end $$;
create or replace function proveedor_baja(p_id int, p_usuario text default null) returns void
language plpgsql security definer set search_path = public as $$
begin perform fn_set_usuario(p_usuario); perform fn_exigir('catalogo.editar');
  update proveedor set activo = false where id_proveedor = p_id;
  if not found then raise exception 'El proveedor no existe.' using errcode = 'P0001'; end if; end $$;
create or replace function proveedor_reactivar(p_id int, p_usuario text default null) returns void
language plpgsql security definer set search_path = public as $$
begin perform fn_set_usuario(p_usuario); perform fn_exigir('catalogo.editar');
  update proveedor set activo = true where id_proveedor = p_id;
  if not found then raise exception 'El proveedor no existe.' using errcode = 'P0001'; end if; end $$;
create or replace function cliente_baja(p_id int, p_usuario text default null) returns void
language plpgsql security definer set search_path = public as $$
begin perform fn_set_usuario(p_usuario); perform fn_exigir('clientes.editar');
  update cliente set activo = false where id_cliente = p_id;
  if not found then raise exception 'El cliente no existe.' using errcode = 'P0001'; end if; end $$;
create or replace function cliente_reactivar(p_id int, p_usuario text default null) returns void
language plpgsql security definer set search_path = public as $$
begin perform fn_set_usuario(p_usuario); perform fn_exigir('clientes.editar');
  update cliente set activo = true where id_cliente = p_id;
  if not found then raise exception 'El cliente no existe.' using errcode = 'P0001'; end if; end $$;

create or replace function lote_bloquear(p_id int, p_motivo text, p_usuario text default null) returns void
language plpgsql security definer set search_path = public as $$
declare v_estado estado_lote;
begin
  perform fn_set_usuario(p_usuario); perform fn_exigir('lotes.editar');
  if nullif(trim(p_motivo), '') is null then
    raise exception 'Escriba el motivo del bloqueo.' using errcode = 'P0001';
  end if;
  select estado into v_estado from lote where id_lote = p_id for update;
  if not found then raise exception 'El lote no existe.' using errcode = 'P0001'; end if;
  if v_estado = 'BLOQUEADO' then raise exception 'El lote ya está bloqueado.' using errcode = 'P0001'; end if;
  perform set_config('lotesmart.interno', '1', true);
  update lote set estado = 'BLOQUEADO', motivo_bloqueo = left(trim(p_motivo), 200) where id_lote = p_id;
  perform set_config('lotesmart.interno', '0', true);
end $$;

-- =====================================================================
-- 4. CUENTAS
--  Un alta solo se liga con una cuenta cuyo correo YA está confirmado.
-- =====================================================================
create or replace function fn_correo_pendiente(p_auth uuid) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare v boolean;
begin
  if to_regclass('auth.users') is null then return false; end if;
  execute 'select email_confirmed_at is null from auth.users where id = $1' into v using p_auth;
  return coalesce(v, false);
end $$;

create or replace function fn_exigir(p_permiso text) returns void language plpgsql stable security definer set search_path = public as $$
declare v_activo boolean; v_rol text; v_desc text;
begin
  if fn_uid() is null then
    if coalesce(current_setting('role', true), 'none') in ('anon', 'authenticated') then
      raise exception 'Inicia sesión para continuar.' using errcode = 'P0001';
    end if;
    return;   -- SQL Editor / instalación
  end if;
  select u.activo, r.nombre into v_activo, v_rol from usuario u join rol r on r.id_rol = u.id_rol where u.auth_id = fn_uid();
  if not found then
    raise exception 'Tu cuenta no está autorizada en LoteSmart. Pide a un administrador que te dé de alta.' using errcode = 'P0001';
  end if;
  if not v_activo then
    raise exception 'Tu usuario está desactivado. Habla con un administrador.' using errcode = 'P0001';
  end if;
  if p_permiso is not null and not exists (
       select 1 from usuario u join rol_permiso rp on rp.id_rol = u.id_rol where u.auth_id = fn_uid() and rp.permiso = p_permiso) then
    select descripcion into v_desc from permiso where clave = p_permiso;
    raise exception 'Tu rol (%) no tiene permiso para: %.', v_rol, lower(coalesce(v_desc, p_permiso)) using errcode = 'P0001';
  end if;
end $$;

create or replace function mi_perfil() returns jsonb language plpgsql security definer set search_path = public as $$
declare c jsonb := nullif(current_setting('request.jwt.claims', true), '')::jsonb; v usuario%rowtype; r rol%rowtype;
begin
  if fn_uid() is null then raise exception 'Inicia sesión para continuar.' using errcode = 'P0001'; end if;
  select * into v from usuario where auth_id = fn_uid();
  if not found then
    if fn_correo_pendiente(fn_uid()) then
      raise exception 'Tu cuenta no está autorizada todavía: confirma tu correo.' using errcode = 'P0001';
    end if;
    -- ¿Un administrador lo dio de alta con este correo?
    update usuario set auth_id = fn_uid()
     where auth_id is null and lower(email) = lower(coalesce(c ->> 'email', ''))
    returning * into v;
    if v.id_usuario is null then
      if exists (select 1 from usuario u join rol_permiso rp on rp.id_rol = u.id_rol
                  where u.activo and rp.permiso = 'usuarios.administrar') then
        raise exception 'Tu cuenta no está autorizada en LoteSmart. Pide a un administrador que te dé de alta.' using errcode = 'P0001';
      end if;
      insert into usuario (auth_id, email, nombre, id_rol)
      values (fn_uid(), coalesce(c ->> 'email', 'sin-correo'),
              coalesce(nullif(trim(c -> 'user_metadata' ->> 'nombre'), ''), split_part(coalesce(c ->> 'email', 'usuario'), '@', 1)),
              (select id_rol from rol where clave = 'ADMIN'))
      returning * into v;
    end if;
  end if;
  select * into r from rol where id_rol = v.id_rol;
  return jsonb_build_object('id_usuario', v.id_usuario, 'nombre', v.nombre, 'email', v.email, 'activo', v.activo,
    'rol', r.clave, 'rol_nombre', r.nombre,
    'permisos', (select coalesce(jsonb_agg(permiso order by permiso), '[]'::jsonb) from rol_permiso where id_rol = v.id_rol));
end $$;

create or replace function usuario_crear(p_email text, p_nombre text, p_id_rol int, p_usuario text default null)
returns int language plpgsql security definer set search_path = public as $$
declare v_id int; v_auth uuid; v_email text := lower(trim(p_email));
begin
  perform fn_set_usuario(p_usuario); perform fn_exigir('usuarios.administrar');
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'El correo no tiene un formato válido.' using errcode = 'P0001';
  end if;
  if exists (select 1 from usuario where lower(email) = v_email) then
    raise exception 'Ya existe un usuario con el correo %.', v_email using errcode = 'P0001';
  end if;
  perform fn_validar_nombre(p_nombre, null);
  if to_regclass('auth.users') is not null then
    execute 'select id from auth.users where lower(email) = $1 and email_confirmed_at is not null limit 1' into v_auth using v_email;
  end if;
  insert into usuario (auth_id, email, nombre, id_rol) values (v_auth, v_email, trim(p_nombre), p_id_rol)
  returning id_usuario into v_id;
  return v_id;
end $$;

create or replace function fn_perfil_desde_auth() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.email_confirmed_at is null then return new; end if;   -- sin confirmar no se liga
  if exists (select 1 from public.usuario where auth_id = new.id) then return new; end if;
  update public.usuario set auth_id = new.id where auth_id is null and lower(email) = lower(coalesce(new.email, ''));
  if not found and not exists (select 1 from public.usuario u join public.rol_permiso rp on rp.id_rol = u.id_rol
                                where u.activo and rp.permiso = 'usuarios.administrar') then
    -- Instalación nueva sin administrador: la primera cuenta lo será.
    insert into public.usuario (auth_id, email, nombre, id_rol)
    values (new.id, coalesce(new.email, 'sin-correo'),
            coalesce(nullif(trim(new.raw_user_meta_data ->> 'nombre'), ''), split_part(coalesce(new.email, 'usuario'), '@', 1)),
            (select id_rol from public.rol where clave = 'ADMIN'))
    on conflict do nothing;
  end if;
  return new;
end $$;

do $$
begin
  if to_regclass('auth.users') is null then return; end if;
  execute 'drop trigger if exists lotesmart_perfil_nuevo on auth.users';
  execute 'create trigger lotesmart_perfil_nuevo after insert or update of email_confirmed_at on auth.users
           for each row execute function public.fn_perfil_desde_auth()';
end $$;

create or replace function mi_nombre(p_nombre text) returns void language plpgsql security definer set search_path = public as $$
declare v usuario%rowtype;
begin
  perform fn_exigir(null);
  select * into v from usuario where auth_id = fn_uid();
  if lower(trim(p_nombre)) <> lower(trim(v.nombre)) then
    perform fn_validar_nombre(p_nombre, v.id_usuario);
  end if;
  update usuario set nombre = trim(p_nombre) where id_usuario = v.id_usuario;
end $$;

create or replace function usuario_actualizar(p_id_usuario int, p_nombre text, p_id_rol int, p_activo boolean, p_usuario text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_antes text;
begin
  perform fn_set_usuario(p_usuario); perform fn_exigir('usuarios.administrar');
  select nombre into v_antes from usuario where id_usuario = p_id_usuario;
  if not found then raise exception 'El usuario no existe.' using errcode = 'P0001'; end if;
  if lower(trim(p_nombre)) <> lower(trim(v_antes)) then
    perform fn_validar_nombre(p_nombre, p_id_usuario);
  end if;
  update usuario set nombre = trim(p_nombre), id_rol = p_id_rol, activo = p_activo where id_usuario = p_id_usuario;
  -- Un alta pendiente (que nunca ha entrado) no cuenta como administrador.
  if not exists (select 1 from usuario u join rol_permiso rp on rp.id_rol = u.id_rol
                  where u.activo and u.auth_id is not null and rp.permiso = 'usuarios.administrar') then
    raise exception 'Debe quedar al menos un administrador activo que ya pueda entrar.' using errcode = 'P0001';
  end if;
end $$;

-- =====================================================================
-- 5. HISTÓRICO DE ELIMINACIONES
--  Antes de que una fila desaparezca, un trigger guarda una copia completa
--  en historial.registro_eliminado, en la misma transacción. Si la copia
--  falla, la fila no se borra. El esquema no está expuesto en la API.
-- =====================================================================
create schema if not exists historial;
revoke all on schema historial from public, anon, authenticated;

create table if not exists historial.registro_eliminado (
  id_historial        bigint generated always as identity primary key,
  tabla               varchar(30)  not null,
  id_registro         bigint,
  descripcion         varchar(200),
  datos               jsonb        not null,
  motivo              varchar(200) not null,
  eliminado_por       varchar(120) not null,
  eliminado_usuario_id int,
  eliminado_auth_uid  uuid,
  eliminado_en        timestamptz  not null default now(),
  restaurado_en       timestamptz,
  restaurado_por      varchar(120),
  restaurado_auth_uid uuid
);
create index if not exists ix_hist_tabla on historial.registro_eliminado (tabla, id_registro);
create index if not exists ix_hist_fecha on historial.registro_eliminado (eliminado_en);
alter table historial.registro_eliminado enable row level security;
revoke all on historial.registro_eliminado from public, anon, authenticated;

create or replace function historial.trg_archivar() returns trigger
language plpgsql security definer set search_path = public as $$
declare v jsonb := to_jsonb(old);
begin
  insert into historial.registro_eliminado
    (tabla, id_registro, descripcion, datos, motivo, eliminado_por, eliminado_usuario_id, eliminado_auth_uid)
  values (
    tg_table_name,
    case when tg_nargs > 0 then (v ->> tg_argv[0])::bigint end,
    left(coalesce(v ->> 'nombre', v ->> 'codigo_lote', v ->> 'permiso', v ->> 'clave'), 200),
    v,
    left(coalesce(nullif(trim(current_setting('lotesmart.motivo', true)), ''), 'Sin motivo especificado'), 200),
    public.fn_usuario(),
    (select id_usuario from public.usuario where auth_id = public.fn_uid()),
    public.fn_uid());
  return old;
end $$;

-- El histórico no se borra ni se altera. Solo se puede marcar como restaurado.
create or replace function historial.trg_proteger() returns trigger language plpgsql as $$
begin
  if tg_op = 'UPDATE' and old.restaurado_en is null and public.fn_restaurando()
     and (to_jsonb(new) - 'restaurado_en' - 'restaurado_por' - 'restaurado_auth_uid')
       = (to_jsonb(old) - 'restaurado_en' - 'restaurado_por' - 'restaurado_auth_uid') then
    return new;
  end if;
  raise exception 'El histórico no se puede modificar ni borrar.' using errcode = 'P0001';
end $$;
drop trigger if exists trg_hist_proteger on historial.registro_eliminado;
create trigger trg_hist_proteger before update or delete on historial.registro_eliminado
  for each row execute function historial.trg_proteger();
drop trigger if exists trg_hist_truncate on historial.registro_eliminado;
create trigger trg_hist_truncate before truncate on historial.registro_eliminado
  for each statement execute function historial.trg_proteger();

-- "zz_" hace que se ejecute después de las reglas que impiden borrar.
drop trigger if exists zz_archivar on producto;
create trigger zz_archivar before delete on producto      for each row execute function historial.trg_archivar('id_producto');
drop trigger if exists zz_archivar on proveedor;
create trigger zz_archivar before delete on proveedor     for each row execute function historial.trg_archivar('id_proveedor');
drop trigger if exists zz_archivar on cliente;
create trigger zz_archivar before delete on cliente       for each row execute function historial.trg_archivar('id_cliente');
drop trigger if exists zz_archivar on lote;
create trigger zz_archivar before delete on lote          for each row execute function historial.trg_archivar('id_lote');
drop trigger if exists zz_archivar on unidad_medida;
create trigger zz_archivar before delete on unidad_medida for each row execute function historial.trg_archivar('id_unidad');
drop trigger if exists zz_archivar on usuario;
create trigger zz_archivar before delete on usuario       for each row execute function historial.trg_archivar('id_usuario');
drop trigger if exists zz_archivar on rol_permiso;
create trigger zz_archivar before delete on rol_permiso   for each row execute function historial.trg_archivar('id_rol');
drop trigger if exists zz_archivar on rol;
create trigger zz_archivar before delete on rol           for each row execute function historial.trg_archivar('id_rol');
drop trigger if exists zz_archivar on permiso;
create trigger zz_archivar before delete on permiso       for each row execute function historial.trg_archivar();

-- TRUNCATE no dispara los triggers por fila: se bloquea.
create or replace function trg_sin_truncate() returns trigger language plpgsql as $$
begin
  raise exception 'No se permite vaciar la tabla %.', tg_table_name using errcode = 'P0001';
end $$;
do $$
declare t text;
begin
  foreach t in array array['producto','proveedor','cliente','lote','venta','movimiento','auditoria',
                           'unidad_medida','usuario','rol','permiso','rol_permiso'] loop
    execute format('drop trigger if exists trg_sin_truncate on public.%I', t);
    execute format('create trigger trg_sin_truncate before truncate on public.%I for each statement execute function public.trg_sin_truncate()', t);
  end loop;
end $$;

-- Vistas de consulta por tabla (historial_<tabla>), para el SQL Editor.
do $$
declare t text;
begin
  foreach t in array array['producto','proveedor','cliente','lote','unidad_medida','usuario','rol_permiso'] loop
    execute format('drop view if exists historial.%I', 'historial_' || t);
    execute format($v$create view historial.%I as
      select h.id_historial, h.motivo, h.eliminado_por, h.eliminado_en, h.restaurado_en, h.restaurado_por, d.*
        from historial.registro_eliminado h
       cross join lateral jsonb_populate_record(null::public.%I, h.datos) d
       where h.tabla = %L$v$, 'historial_' || t, t, t);
  end loop;
end $$;

-- ---------- Eliminar (ahora con motivo) ----------
drop function if exists producto_eliminar(int, text);
drop function if exists proveedor_eliminar(int, text);
drop function if exists cliente_eliminar(int, text);
drop function if exists lote_eliminar(int, text);
drop function if exists usuario_eliminar(int, text);

create or replace function producto_eliminar(p_id int, p_usuario text default null, p_motivo text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform fn_set_usuario(p_usuario); perform fn_exigir('registros.eliminar');
  perform set_config('lotesmart.motivo', coalesce(p_motivo, ''), true);
  delete from producto where id_producto = p_id;
  if not found then raise exception 'El producto no existe.' using errcode = 'P0001'; end if;
  perform set_config('lotesmart.motivo', '', true);
end $$;
create or replace function proveedor_eliminar(p_id int, p_usuario text default null, p_motivo text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform fn_set_usuario(p_usuario); perform fn_exigir('registros.eliminar');
  perform set_config('lotesmart.motivo', coalesce(p_motivo, ''), true);
  delete from proveedor where id_proveedor = p_id;
  if not found then raise exception 'El proveedor no existe.' using errcode = 'P0001'; end if;
  perform set_config('lotesmart.motivo', '', true);
end $$;
create or replace function cliente_eliminar(p_id int, p_usuario text default null, p_motivo text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform fn_set_usuario(p_usuario); perform fn_exigir('registros.eliminar');
  perform set_config('lotesmart.motivo', coalesce(p_motivo, ''), true);
  delete from cliente where id_cliente = p_id;
  if not found then raise exception 'El cliente no existe.' using errcode = 'P0001'; end if;
  perform set_config('lotesmart.motivo', '', true);
end $$;
create or replace function lote_eliminar(p_id int, p_usuario text default null, p_motivo text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform fn_set_usuario(p_usuario); perform fn_exigir('registros.eliminar');
  perform set_config('lotesmart.motivo', coalesce(p_motivo, ''), true);
  delete from lote where id_lote = p_id;
  if not found then raise exception 'El lote no existe.' using errcode = 'P0001'; end if;
  perform set_config('lotesmart.motivo', '', true);
end $$;
create or replace function usuario_eliminar(p_id_usuario int, p_usuario text default null, p_motivo text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform fn_set_usuario(p_usuario); perform fn_exigir('usuarios.administrar');
  perform set_config('lotesmart.motivo', coalesce(p_motivo, ''), true);
  delete from usuario where id_usuario = p_id_usuario and auth_id is null;
  if not found then
    raise exception 'Solo se pueden eliminar altas pendientes. A un usuario con cuenta, desactívalo.' using errcode = 'P0001';
  end if;
  perform set_config('lotesmart.motivo', '', true);
end $$;

create or replace function rol_permiso_cambiar(p_id_rol int, p_permiso text, p_conceder boolean, p_usuario text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_rol text;
begin
  perform fn_set_usuario(p_usuario); perform fn_exigir('usuarios.administrar');
  select clave into v_rol from rol where id_rol = p_id_rol;
  if v_rol is null then raise exception 'El rol no existe.' using errcode = 'P0001'; end if;
  if v_rol = 'ADMIN' and p_permiso = 'usuarios.administrar' and not p_conceder then
    raise exception 'El rol Administrador siempre conserva la administración de usuarios.' using errcode = 'P0001';
  end if;
  if p_conceder then
    insert into rol_permiso (id_rol, permiso) values (p_id_rol, p_permiso) on conflict do nothing;
  else
    perform set_config('lotesmart.motivo', 'Permiso retirado desde Usuarios y permisos', true);
    delete from rol_permiso where id_rol = p_id_rol and permiso = p_permiso;
    perform set_config('lotesmart.motivo', '', true);
  end if;
  insert into auditoria (tabla, id_registro, accion, detalle)
  values ('rol_permiso', p_id_rol, 'MODIFICACION', 'rol: ' || v_rol || '; permiso: ' || p_permiso || '; ' || case when p_conceder then 'concedido' else 'retirado' end);
end $$;

-- ---------- Restaurar desde el histórico ----------
create or replace function restaurar_registro(p_id_historial bigint, p_usuario text default null)
returns void language plpgsql security definer set search_path = public as $$
declare h historial.registro_eliminado%rowtype;
begin
  perform fn_set_usuario(p_usuario); perform fn_exigir('registros.eliminar');
  select * into h from historial.registro_eliminado where id_historial = p_id_historial for update;
  if not found then raise exception 'Ese registro no está en el histórico.' using errcode = 'P0001'; end if;
  if h.restaurado_en is not null then raise exception 'Ese registro ya fue restaurado.' using errcode = 'P0001'; end if;
  if h.tabla = 'usuario' then perform fn_exigir('usuarios.administrar'); end if;
  if h.tabla not in ('producto','proveedor','cliente','lote','unidad_medida','usuario') then
    raise exception 'Los permisos se vuelven a conceder desde Usuarios y permisos.' using errcode = 'P0001';
  end if;

  perform set_config('lotesmart.restaurar', '1', true);
  begin
    execute format('insert into public.%I overriding system value select * from jsonb_populate_record(null::public.%I, $1)', h.tabla, h.tabla)
      using h.datos;
  exception
    when unique_violation then
      raise exception 'No se puede restaurar: ya existe otro registro con el mismo SKU, RFC, nombre, correo o código.' using errcode = 'P0001';
    when foreign_key_violation then
      raise exception 'No se puede restaurar: primero restaura el registro del que depende (producto, proveedor o unidad).' using errcode = 'P0001';
  end;
  update historial.registro_eliminado
     set restaurado_en = now(), restaurado_por = fn_usuario(), restaurado_auth_uid = fn_uid()
   where id_historial = p_id_historial;
  perform set_config('lotesmart.restaurar', '0', true);
end $$;

-- =====================================================================
-- 6. AUDITORÍA CON ANTES / DESPUÉS
-- =====================================================================
create or replace function trg_auditar() returns trigger language plpgsql as $$
declare
  v_pk text := tg_argv[0];
  v_old jsonb; v_new jsonb; v_id bigint; v_accion text; v_det text := ''; k text;
  v_omitir text[] := array['creado_en','fecha_entrada','fecha','usuario','usuario_uid','registrado_por','registrado_uid','actualizado_en'];
begin
  if tg_op = 'INSERT' then
    v_new := to_jsonb(new); v_id := (v_new->>v_pk)::bigint;
    v_accion := case when fn_restaurando() then 'RESTAURACION' else 'ALTA' end;
    select left(string_agg(key || ': ' || value, '; '), 500) into v_det
      from jsonb_each_text(v_new) where value is not null and key <> v_pk and not key = any(v_omitir);
  elsif tg_op = 'DELETE' then
    v_old := to_jsonb(old); v_id := (v_old->>v_pk)::bigint; v_accion := 'ELIMINACION';
    select left(string_agg(key || ': ' || value, '; '), 500) into v_det
      from jsonb_each_text(v_old) where value is not null and key <> v_pk and not key = any(v_omitir);
    if nullif(trim(current_setting('lotesmart.motivo', true)), '') is not null then
      v_det := left('motivo: ' || trim(current_setting('lotesmart.motivo', true)) || '; ' || v_det, 500);
    end if;
  else
    v_old := to_jsonb(old); v_new := to_jsonb(new); v_id := (v_new->>v_pk)::bigint;
    for k in select jsonb_object_keys(v_new) loop
      if k not in ('cantidad_disponible', 'actualizado_en') and (v_old->k) is distinct from (v_new->k) then
        v_det := v_det || k || ': ' || coalesce(v_old->>k, '∅') || ' → ' || coalesce(v_new->>k, '∅') || '; ';
      end if;
    end loop;
    if v_det = '' then return null; end if;  -- solo cambió la existencia (ya queda en movimiento)
    v_accion := case
      when v_old ? 'activo' and (v_old->>'activo')::boolean and not (v_new->>'activo')::boolean then 'BAJA'
      when v_old ? 'activo' and not (v_old->>'activo')::boolean and (v_new->>'activo')::boolean then 'REACTIVACION'
      when tg_table_name = 'venta' and v_new->>'estado' = 'CANCELADA' then 'CANCELACION'
      when tg_table_name = 'lote'  and (v_old->>'estado') <> (v_new->>'estado') then 'CAMBIO_ESTADO'
      else 'MODIFICACION' end;
    v_det := left(v_det, 500);
  end if;
  insert into auditoria (tabla, id_registro, accion, detalle, datos_antes, datos_despues)
  values (tg_table_name, v_id, v_accion, v_det, v_old, v_new);
  return null;
end $$;
drop trigger if exists trg_aud_unidad on unidad_medida;
create trigger trg_aud_unidad after insert or update or delete on unidad_medida for each row execute function trg_auditar('id_unidad');

create or replace function trg_auditoria_inmutable() returns trigger language plpgsql as $$
begin
  raise exception 'La auditoría no se puede modificar ni borrar.' using errcode = 'P0001';
end $$;
drop trigger if exists trg_aud_inmutable on auditoria;
create trigger trg_aud_inmutable before update or delete on auditoria for each row execute function trg_auditoria_inmutable();

-- =====================================================================
-- 7. ALTAS Y CAMBIOS: VALIDACIONES Y EDICIÓN SIMULTÁNEA
-- =====================================================================
-- "actualizado_en" cambia solo cuando alguien modifica datos (no al vender).
create or replace function trg_tocar() returns trigger language plpgsql as $$
begin
  if (to_jsonb(new) - 'actualizado_en' - 'cantidad_disponible' - 'estado')
     is distinct from (to_jsonb(old) - 'actualizado_en' - 'cantidad_disponible' - 'estado') then
    new.actualizado_en := clock_timestamp();
  end if;
  return new;
end $$;
do $$
declare t text;
begin
  foreach t in array array['producto','proveedor','cliente','lote'] loop
    execute format('drop trigger if exists zz_tocar on public.%I', t);
    execute format('create trigger zz_tocar before update on public.%I for each row execute function public.trg_tocar()', t);
  end loop;
end $$;

create or replace function fn_exigir_version(p_actual timestamptz, p_version timestamptz) returns void language plpgsql immutable as $$
begin
  if p_version is not null and p_actual is distinct from p_version then
    raise exception 'Otra persona modificó este registro mientras lo editabas. Cierra, actualiza el listado y vuelve a intentar.' using errcode = 'P0001';
  end if;
end $$;

-- La fecha incluida en el RFC (AAMMDD) debe existir.
create or replace function fn_rfc_fecha_valida(p_rfc text) returns boolean language plpgsql immutable as $$
declare d text := substring(upper(p_rfc) from '^[A-ZÑ&]{3,4}([0-9]{6})');
begin
  if d is null then return false; end if;
  perform make_date(2000 + substr(d, 1, 2)::int, substr(d, 3, 2)::int, substr(d, 5, 2)::int);
  return true;
exception when others then return false;
end $$;

-- Solo revisa lo que se está escribiendo: los datos anteriores no se bloquean.
create or replace function trg_validar_contacto() returns trigger language plpgsql as $$
declare n jsonb := to_jsonb(new); o jsonb := case when tg_op = 'UPDATE' then to_jsonb(old) else '{}'::jsonb end;
begin
  if fn_restaurando() then return new; end if;
  if n->>'telefono' is not null and (n->>'telefono') is distinct from (o->>'telefono')
     and not ((n->>'telefono') ~ '^[0-9+(). -]{7,20}$') then
    raise exception 'El teléfono solo admite números, espacios y + ( ) . - (de 7 a 20 caracteres).' using errcode = 'P0001';
  end if;
  if n->>'rfc' is not null and (n->>'rfc') is distinct from (o->>'rfc') and not fn_rfc_fecha_valida(n->>'rfc') then
    raise exception 'La fecha dentro del RFC no existe. Revisa los 6 dígitos (año, mes y día).' using errcode = 'P0001';
  end if;
  if tg_table_name = 'cliente' and lower(n->>'nombre') is distinct from lower(o->>'nombre')
     and exists (select 1 from cliente c where lower(c.nombre) = lower(n->>'nombre') and c.id_cliente is distinct from (n->>'id_cliente')::int) then
    raise exception 'Ya existe un cliente con ese nombre.' using errcode = 'P0001';
  end if;
  return new;
end $$;
-- "trg_z" corre después de la normalización de textos (trg_*_norm).
drop trigger if exists trg_z_validar on proveedor;
create trigger trg_z_validar before insert or update on proveedor for each row execute function trg_validar_contacto();
drop trigger if exists trg_z_validar on cliente;
create trigger trg_z_validar before insert or update on cliente for each row execute function trg_validar_contacto();

drop function if exists producto_guardar(int, text, text, int, numeric, int, int, text);
create or replace function producto_guardar(p_id int, p_sku text, p_nombre text, p_id_unidad int,
  p_precio_venta numeric, p_stock_minimo int, p_dias_minimos_venta int, p_usuario text default null, p_version timestamptz default null)
returns int language plpgsql security definer set search_path = public as $$
declare v_id int; v_ver timestamptz;
begin
  perform fn_set_usuario(p_usuario); perform fn_exigir('catalogo.editar');
  if p_id is null then
    insert into producto (sku, nombre, id_unidad, precio_venta, stock_minimo, dias_minimos_venta)
    values (p_sku, p_nombre, p_id_unidad, p_precio_venta, coalesce(p_stock_minimo, 0), coalesce(p_dias_minimos_venta, 0))
    returning id_producto into v_id;
  else
    select actualizado_en into v_ver from producto where id_producto = p_id for update;
    if not found then raise exception 'El producto no existe.' using errcode = 'P0001'; end if;
    perform fn_exigir_version(v_ver, p_version);
    update producto set sku = p_sku, nombre = p_nombre, id_unidad = p_id_unidad, precio_venta = p_precio_venta,
           stock_minimo = coalesce(p_stock_minimo, 0), dias_minimos_venta = coalesce(p_dias_minimos_venta, 0)
     where id_producto = p_id returning id_producto into v_id;
  end if;
  return v_id;
end $$;

drop function if exists proveedor_guardar(int, text, text, text, text);
create or replace function proveedor_guardar(p_id int, p_rfc text, p_nombre text, p_telefono text,
  p_usuario text default null, p_version timestamptz default null)
returns int language plpgsql security definer set search_path = public as $$
declare v_id int; v_ver timestamptz;
begin
  perform fn_set_usuario(p_usuario); perform fn_exigir('catalogo.editar');
  if p_id is null then
    insert into proveedor (rfc, nombre, telefono) values (p_rfc, p_nombre, p_telefono) returning id_proveedor into v_id;
  else
    select actualizado_en into v_ver from proveedor where id_proveedor = p_id for update;
    if not found then raise exception 'El proveedor no existe.' using errcode = 'P0001'; end if;
    perform fn_exigir_version(v_ver, p_version);
    update proveedor set rfc = p_rfc, nombre = p_nombre, telefono = p_telefono
     where id_proveedor = p_id returning id_proveedor into v_id;
  end if;
  return v_id;
end $$;

drop function if exists cliente_guardar(int, text, text, text, text, text);
create or replace function cliente_guardar(p_id int, p_nombre text, p_rfc text, p_telefono text, p_correo text,
  p_usuario text default null, p_version timestamptz default null)
returns int language plpgsql security definer set search_path = public as $$
declare v_id int; v_ver timestamptz;
begin
  perform fn_set_usuario(p_usuario); perform fn_exigir('clientes.editar');
  if p_id is null then
    insert into cliente (nombre, rfc, telefono, correo) values (p_nombre, p_rfc, p_telefono, p_correo) returning id_cliente into v_id;
  else
    select actualizado_en into v_ver from cliente where id_cliente = p_id for update;
    if not found then raise exception 'El cliente no existe.' using errcode = 'P0001'; end if;
    perform fn_exigir_version(v_ver, p_version);
    update cliente set nombre = p_nombre, rfc = p_rfc, telefono = p_telefono, correo = p_correo
     where id_cliente = p_id returning id_cliente into v_id;
  end if;
  return v_id;
end $$;

drop function if exists lote_modificar(int, int, int, text, date, int, numeric, text);
create or replace function lote_modificar(p_id int, p_id_producto int, p_id_proveedor int, p_codigo_lote text,
  p_fecha_caducidad date, p_cantidad int, p_costo_unitario numeric, p_usuario text default null, p_version timestamptz default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_ver timestamptz;
begin
  perform fn_set_usuario(p_usuario); perform fn_exigir('lotes.editar');
  select actualizado_en into v_ver from lote where id_lote = p_id for update;
  if not found then raise exception 'El lote no existe.' using errcode = 'P0001'; end if;
  perform fn_exigir_version(v_ver, p_version);
  -- Quien no puede ver costos tampoco los cambia: se conserva el actual.
  update lote set id_producto = p_id_producto, id_proveedor = p_id_proveedor, codigo_lote = p_codigo_lote,
         fecha_caducidad = p_fecha_caducidad, cantidad_inicial = p_cantidad,
         costo_unitario = coalesce(p_costo_unitario, costo_unitario)
   where id_lote = p_id;
end $$;

-- ---------- Unidades de medida ----------
create or replace function unidad_modificar(p_id int, p_clave text, p_nombre text, p_usuario text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform fn_set_usuario(p_usuario); perform fn_exigir('catalogo.editar');
  update unidad_medida set clave = upper(trim(p_clave)), nombre = trim(p_nombre) where id_unidad = p_id;
  if not found then raise exception 'La unidad no existe.' using errcode = 'P0001'; end if;
end $$;
create or replace function unidad_eliminar(p_id int, p_usuario text default null, p_motivo text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform fn_set_usuario(p_usuario); perform fn_exigir('registros.eliminar');
  if exists (select 1 from producto where id_unidad = p_id) then
    raise exception 'Hay productos que usan esta unidad: no se puede eliminar.' using errcode = 'P0001';
  end if;
  perform set_config('lotesmart.motivo', coalesce(p_motivo, ''), true);
  delete from unidad_medida where id_unidad = p_id;
  if not found then raise exception 'La unidad no existe.' using errcode = 'P0001'; end if;
  perform set_config('lotesmart.motivo', '', true);
end $$;

-- =====================================================================
-- 8. COSTOS Y MÁRGENES SOLO CON PERMISO
--  La columna lote.costo_unitario deja de ser legible directamente. Las
--  vistas y reportes la obtienen con fn_costo(), que devuelve NULL a
--  quien no tiene el permiso "costos.ver".
-- =====================================================================
create or replace function fn_costo(p_id_lote int) returns numeric
language sql stable security definer set search_path = public as
$$ select costo_unitario from lote where id_lote = p_id_lote and fn_tiene_permiso('costos.ver') $$;

create or replace view v_lote_detalle with (security_invoker = on) as
select l.id_lote, l.codigo_lote, l.id_producto, p.sku, p.nombre as producto, u.clave as unidad,
       l.id_proveedor, pr.nombre as proveedor, l.fecha_caducidad, l.fecha_entrada,
       l.cantidad_inicial, l.cantidad_disponible, c.costo::numeric(10,2) as costo_unitario, l.estado, l.motivo_bloqueo,
       (l.fecha_caducidad - fn_hoy()) as dias_restantes,
       case when l.estado = 'VIGENTE' and l.fecha_caducidad < fn_hoy() then 'CADUCADO'
            when l.estado <> 'VIGENTE' then l.estado::text
            when l.fecha_caducidad - fn_hoy() < 30 then 'ROJO'
            when l.fecha_caducidad - fn_hoy() <= 60 then 'AMARILLO'
            else 'VERDE' end as semaforo,
       round(l.cantidad_disponible * c.costo, 2) as valor_existencia,
       (l.estado = 'VIGENTE' and l.fecha_caducidad - fn_hoy() >= p.dias_minimos_venta) as vendible,
       exists (select 1 from movimiento m where m.id_lote = l.id_lote) as tiene_movimientos,
       l.actualizado_en, l.registrado_por
  from lote l
  join producto p       on p.id_producto = l.id_producto
  join unidad_medida u  on u.id_unidad = p.id_unidad
  join proveedor pr     on pr.id_proveedor = l.id_proveedor
 cross join lateral (select fn_costo(l.id_lote) as costo) c;

create or replace view v_producto with (security_invoker = on) as
select p.id_producto, p.sku, p.nombre, p.id_unidad, u.clave as unidad, p.precio_venta,
       p.stock_minimo, p.dias_minimos_venta, p.activo, p.creado_en,
       coalesce(s.stock_vigente, 0)  as stock_vigente,
       coalesce(s.stock_vendible, 0) as stock_vendible,
       coalesce(s.lotes, 0)          as lotes,
       (coalesce(s.stock_vigente, 0) < p.stock_minimo) as alerta_reorden,
       p.imagen_path, p.actualizado_en
  from producto p
  join unidad_medida u on u.id_unidad = p.id_unidad
  left join lateral (
    select count(*) as lotes,
           sum(l.cantidad_disponible) filter (where l.estado = 'VIGENTE' and l.fecha_caducidad >= fn_hoy()) as stock_vigente,
           sum(l.cantidad_disponible) filter (where l.estado = 'VIGENTE'
                                              and l.fecha_caducidad - fn_hoy() >= p.dias_minimos_venta) as stock_vendible
      from lote l where l.id_producto = p.id_producto) s on true;

create or replace view v_proveedor with (security_invoker = on) as
select pr.id_proveedor, pr.rfc, pr.nombre, pr.telefono, pr.activo, pr.creado_en,
       (select count(*) from lote l where l.id_proveedor = pr.id_proveedor) as lotes,
       pr.actualizado_en
  from proveedor pr;

create or replace view v_cliente with (security_invoker = on) as
select c.id_cliente, c.nombre, c.rfc, c.telefono, c.correo, c.activo, c.creado_en,
       (select count(*) from venta v where v.id_cliente = c.id_cliente and v.estado = 'REGISTRADA') as ventas,
       c.actualizado_en
  from cliente c;

-- "v.fecha" en el GROUP BY permite que los filtros por fecha usen el índice.
create or replace view v_venta_resumen with (security_invoker = on) as
select v.id_venta, fn_folio(v.id_venta) as folio, v.fecha, v.id_cliente, c.nombre as cliente,
       v.estado, v.motivo_cancelacion, v.fecha_cancelacion, v.usuario,
       coalesce(sum(m.cantidad * m.precio_unitario), 0)::numeric(12,2) as total,
       (case when fn_tiene_permiso('costos.ver')
             then coalesce(sum(m.cantidad * (m.precio_unitario - fn_costo(l.id_lote))), 0) end)::numeric(12,2) as margen_bruto,
       coalesce(sum(m.cantidad), 0)  as unidades,
       count(m.id_movimiento)        as lotes_usados
  from venta v
  join cliente c on c.id_cliente = v.id_cliente
  left join movimiento m on m.id_venta = v.id_venta and m.tipo = 'VENTA'
  left join lote l on l.id_lote = m.id_lote
 group by v.id_venta, v.fecha, v.id_cliente, c.nombre;

-- Primer instante de un día en la zona horaria de la operación.
create or replace function fn_inicio_dia(p_dia date) returns timestamptz language sql stable as
$$ select p_dia::timestamp at time zone 'America/Mexico_City' $$;

create or replace view v_tablero with (security_invoker = on) as
select
  coalesce(sum(valor_existencia) filter (where semaforo = 'ROJO'), 0)                         as valor_en_riesgo,
  coalesce(sum(valor_existencia) filter (where estado in ('CADUCADO','BLOQUEADO')), 0)        as valor_no_vendible,
  coalesce(sum(valor_existencia) filter (where estado = 'VIGENTE'), 0)                         as valor_vigente,
  count(*) filter (where semaforo = 'ROJO'     and cantidad_disponible > 0)                    as lotes_rojo,
  count(*) filter (where semaforo = 'AMARILLO' and cantidad_disponible > 0)                    as lotes_amarillo,
  count(*) filter (where semaforo = 'VERDE'    and cantidad_disponible > 0)                    as lotes_verde,
  count(*) filter (where estado = 'CADUCADO'   and cantidad_disponible > 0)                    as lotes_caducados,
  count(*) filter (where estado = 'BLOQUEADO')                                                 as lotes_bloqueados,
  (select count(*) from v_producto where activo and alerta_reorden)                            as productos_reorden,
  (select coalesce(sum(total), 0) from v_venta_resumen
    where estado = 'REGISTRADA' and fecha >= fn_inicio_dia(fn_hoy()) and fecha < fn_inicio_dia(fn_hoy() + 1)) as ventas_hoy
  from v_lote_detalle
having fn_tiene_permiso('tablero.ver');

-- =====================================================================
-- 9. REPORTEADOR
-- =====================================================================
create or replace function rpt_ventas(p_desde date, p_hasta date, p_incluir_canceladas boolean default false)
returns table (folio text, fecha timestamptz, cliente text, estado text, unidades bigint,
               total numeric, costo numeric, margen numeric, usuario text)
language sql stable as $$
  select fn_exigir('reportes.ver');
  select v.folio, v.fecha, v.cliente, v.estado::text, v.unidades, v.total,
         (v.total - v.margen_bruto)::numeric(12,2), v.margen_bruto, v.usuario
    from v_venta_resumen v
   where v.fecha >= fn_inicio_dia(p_desde) and v.fecha < fn_inicio_dia(p_hasta + 1)
     and (p_incluir_canceladas or v.estado = 'REGISTRADA')
   order by v.fecha, v.id_venta;
$$;

create or replace function rpt_ventas_dia(p_desde date, p_hasta date)
returns table (dia date, ventas bigint, importe numeric, margen numeric)
language sql stable as $$
  select fn_exigir('reportes.ver');
  select d::date, count(v.id_venta), coalesce(sum(v.total), 0)::numeric(12,2), sum(v.margen_bruto)::numeric(12,2)
    from generate_series(p_desde, p_hasta, interval '1 day') d
    left join v_venta_resumen v
      on v.fecha >= fn_inicio_dia(d::date) and v.fecha < fn_inicio_dia(d::date + 1) and v.estado = 'REGISTRADA'
   group by d order by d;
$$;

create or replace function rpt_ventas_producto(p_desde date, p_hasta date)
returns table (sku text, producto text, unidad text, ventas bigint, unidades bigint,
               importe numeric, costo numeric, margen numeric, margen_pct numeric)
language sql stable as $$
  select fn_exigir('reportes.ver');
  select p.sku, p.nombre, u.clave, count(distinct v.id_venta), sum(m.cantidad),
         sum(m.cantidad * m.precio_unitario)::numeric(12,2),
         sum(m.cantidad * c.costo)::numeric(12,2),
         sum(m.cantidad * (m.precio_unitario - c.costo))::numeric(12,2),
         round(100 * sum(m.cantidad * (m.precio_unitario - c.costo)) / nullif(sum(m.cantidad * m.precio_unitario), 0), 1)
    from movimiento m
    join venta v on v.id_venta = m.id_venta and v.estado = 'REGISTRADA'
    join lote l on l.id_lote = m.id_lote
    join producto p on p.id_producto = l.id_producto
    join unidad_medida u on u.id_unidad = p.id_unidad
   cross join lateral (select fn_costo(l.id_lote) as costo) c
   where m.tipo = 'VENTA' and v.fecha >= fn_inicio_dia(p_desde) and v.fecha < fn_inicio_dia(p_hasta + 1)
   group by p.id_producto, u.clave
   order by 6 desc, 1;
$$;

create or replace function rpt_ventas_cliente(p_desde date, p_hasta date)
returns table (cliente text, rfc text, ventas bigint, unidades numeric, importe numeric, margen numeric, ultima_compra timestamptz)
language sql stable as $$
  select fn_exigir('reportes.ver');
  select c.nombre, c.rfc, count(v.id_venta), sum(v.unidades)::numeric, sum(v.total)::numeric(12,2),
         sum(v.margen_bruto)::numeric(12,2), max(v.fecha)
    from v_venta_resumen v
    join cliente c on c.id_cliente = v.id_cliente
   where v.estado = 'REGISTRADA' and v.fecha >= fn_inicio_dia(p_desde) and v.fecha < fn_inicio_dia(p_hasta + 1)
   group by c.id_cliente
   order by 5 desc, 1;
$$;

create or replace function rpt_inventario()
returns table (sku text, producto text, unidad text, activo boolean, lotes bigint, stock_vigente bigint, stock_vendible bigint,
               stock_no_vendible bigint, valor_vigente numeric, valor_en_riesgo numeric, valor_no_vendible numeric,
               stock_minimo int, alerta_reorden boolean)
language sql stable as $$
  select fn_exigir('reportes.ver');
  select p.sku, p.nombre, p.unidad, p.activo,
         count(l.id_lote) filter (where l.cantidad_disponible > 0),
         p.stock_vigente, p.stock_vendible,
         coalesce(sum(l.cantidad_disponible) filter (where l.estado in ('CADUCADO','BLOQUEADO')), 0),
         case when fn_tiene_permiso('costos.ver') then coalesce(sum(l.valor_existencia) filter (where l.estado = 'VIGENTE'), 0) end,
         case when fn_tiene_permiso('costos.ver') then coalesce(sum(l.valor_existencia) filter (where l.semaforo = 'ROJO'), 0) end,
         case when fn_tiene_permiso('costos.ver') then coalesce(sum(l.valor_existencia) filter (where l.estado in ('CADUCADO','BLOQUEADO')), 0) end,
         p.stock_minimo, p.alerta_reorden
    from v_producto p
    left join v_lote_detalle l on l.id_producto = p.id_producto
   group by p.id_producto, p.sku, p.nombre, p.unidad, p.activo, p.stock_vigente, p.stock_vendible, p.stock_minimo, p.alerta_reorden
   order by 9 desc nulls last, 2;
$$;

create or replace function rpt_mermas_ajustes(p_desde date, p_hasta date)
returns table (fecha timestamptz, tipo text, codigo_lote text, producto text, cantidad int, valor_costo numeric, motivo text, usuario text)
language sql stable as $$
  select fn_exigir('reportes.ver');
  select m.fecha, m.tipo::text, l.codigo_lote, p.nombre,
         case when m.tipo = 'AJUSTE_POSITIVO' then m.cantidad else -m.cantidad end,
         (case when m.tipo = 'AJUSTE_POSITIVO' then 1 else -1 end * m.cantidad * fn_costo(l.id_lote))::numeric(12,2),
         m.motivo, m.usuario
    from movimiento m
    join lote l on l.id_lote = m.id_lote
    join producto p on p.id_producto = l.id_producto
   where m.tipo in ('MERMA','AJUSTE_NEGATIVO','AJUSTE_POSITIVO')
     and m.fecha >= fn_inicio_dia(p_desde) and m.fecha < fn_inicio_dia(p_hasta + 1)
   order by m.fecha, m.id_movimiento;
$$;

create or replace function rpt_entradas_proveedor(p_desde date, p_hasta date)
returns table (proveedor text, rfc text, lotes bigint, unidades bigint, costo_total numeric, productos text)
language sql stable as $$
  select fn_exigir('reportes.ver');
  select pr.nombre, pr.rfc, count(l.id_lote), sum(l.cantidad_inicial),
         sum(l.cantidad_inicial * fn_costo(l.id_lote))::numeric(12,2),
         string_agg(distinct p.nombre, ', ')
    from lote l
    join proveedor pr on pr.id_proveedor = l.id_proveedor
    join producto p on p.id_producto = l.id_producto
   where l.fecha_entrada >= fn_inicio_dia(p_desde) and l.fecha_entrada < fn_inicio_dia(p_hasta + 1)
   group by pr.id_proveedor
   order by 5 desc nulls last, 1;
$$;

create or replace function rpt_kardex(p_desde date, p_hasta date, p_id_producto int default null)
returns table (fecha timestamptz, producto text, codigo_lote text, concepto text, referencia text,
               entrada int, salida int, saldo bigint, usuario text)
language sql stable as $$
  select fn_exigir('reportes.ver');
  with mov as (
    select l.fecha_entrada as fecha, l.id_producto, l.codigo_lote, 'ENTRADA'::text as concepto,
           pr.nombre::text as referencia, l.cantidad_inicial as entrada, 0 as salida,
           l.registrado_por::text as usuario, l.id_lote::bigint - 1000000000000 as orden
      from lote l join proveedor pr on pr.id_proveedor = l.id_proveedor
    union all
    select m.fecha, l.id_producto, l.codigo_lote, m.tipo::text,
           coalesce(fn_folio(m.id_venta) || ' · ' || c.nombre, m.motivo),
           case when m.tipo in ('AJUSTE_POSITIVO','DEVOLUCION') then m.cantidad else 0 end,
           case when m.tipo in ('VENTA','MERMA','AJUSTE_NEGATIVO') then m.cantidad else 0 end,
           m.usuario::text, m.id_movimiento
      from movimiento m
      join lote l on l.id_lote = m.id_lote
      left join venta v on v.id_venta = m.id_venta
      left join cliente c on c.id_cliente = v.id_cliente
  ), con_saldo as (
    select mov.*, sum(entrada - salida) over (partition by id_producto order by fecha, orden rows between unbounded preceding and current row) as saldo
      from mov where p_id_producto is null or id_producto = p_id_producto
  )
  select s.fecha, p.nombre, s.codigo_lote, s.concepto, s.referencia, s.entrada, s.salida, s.saldo, s.usuario
    from con_saldo s join producto p on p.id_producto = s.id_producto
   where s.fecha >= fn_inicio_dia(p_desde) and s.fecha < fn_inicio_dia(p_hasta + 1)
   order by p.nombre, s.fecha, s.orden;
$$;

-- Bajas, cancelaciones, eliminaciones, reactivaciones y restauraciones.
create or replace function rpt_bajas(p_desde date, p_hasta date)
returns table (fecha timestamptz, tabla text, id_registro bigint, accion text, usuario text, detalle text)
language sql stable as $$
  select fn_exigir('auditoria.ver');
  select a.fecha, a.tabla::text, a.id_registro, a.accion::text, a.usuario::text, a.detalle::text
    from auditoria a
   where a.accion in ('BAJA','CANCELACION','ELIMINACION','REACTIVACION','RESTAURACION')
     and a.fecha >= fn_inicio_dia(p_desde) and a.fecha < fn_inicio_dia(p_hasta + 1)
   order by a.id_auditoria desc;
$$;

-- Histórico de eliminados (para la pantalla Histórico).
create or replace function rpt_eliminados(p_desde date default null, p_hasta date default null)
returns table (id_historial bigint, eliminado_en timestamptz, tabla text, id_registro bigint, descripcion text,
               motivo text, eliminado_por text, restaurado_en timestamptz, restaurado_por text, datos jsonb)
language plpgsql stable security definer set search_path = public as $$
begin
  perform fn_exigir('auditoria.ver');
  return query
  select h.id_historial, h.eliminado_en, h.tabla::text, h.id_registro, h.descripcion::text, h.motivo::text,
         h.eliminado_por::text, h.restaurado_en, h.restaurado_por::text,
         case when fn_tiene_permiso('costos.ver') then h.datos else h.datos - 'costo_unitario' end
    from historial.registro_eliminado h
   where (p_desde is null or h.eliminado_en >= fn_inicio_dia(p_desde))
     and (p_hasta is null or h.eliminado_en < fn_inicio_dia(p_hasta + 1))
   order by h.id_historial desc;
end $$;

-- =====================================================================
-- 10. PERMISOS DE FUNCIONES Y FOTOS
-- =====================================================================
-- La auditoría guarda filas completas (incluido el costo): sin "costos.ver"
-- no se leen las columnas con los datos crudos.
revoke select on auditoria from authenticated;
grant select (id_auditoria, tabla, id_registro, accion, detalle, usuario, fecha, auth_uid) on auditoria to authenticated;
create or replace view v_auditoria with (security_invoker = on) as
select id_auditoria, tabla, id_registro, accion, detalle, usuario, fecha, auth_uid from auditoria;

revoke select on lote from authenticated;
grant select (id_lote, id_producto, id_proveedor, codigo_lote, fecha_caducidad, cantidad_inicial, cantidad_disponible,
              estado, motivo_bloqueo, fecha_entrada, actualizado_en, registrado_por, registrado_uid) on lote to authenticated;

do $$
declare f text;
begin
  foreach f in array array[
    'producto_eliminar(int, text, text)', 'proveedor_eliminar(int, text, text)', 'cliente_eliminar(int, text, text)',
    'lote_eliminar(int, text, text)', 'usuario_eliminar(int, text, text)',
    'producto_guardar(int, text, text, int, numeric, int, int, text, timestamptz)',
    'proveedor_guardar(int, text, text, text, text, timestamptz)',
    'cliente_guardar(int, text, text, text, text, text, timestamptz)',
    'lote_modificar(int, int, int, text, date, int, numeric, text, timestamptz)',
    'unidad_modificar(int, text, text, text)', 'unidad_eliminar(int, text, text)',
    'restaurar_registro(bigint, text)', 'rpt_bajas(date, date)', 'rpt_eliminados(date, date)',
    'fn_costo(int)', 'fn_inicio_dia(date)', 'fn_firma_uid()', 'fn_restaurando()', 'fn_rfc_fecha_valida(text)',
    'fn_exigir_version(timestamptz, timestamptz)'
  ] loop
    execute format('revoke execute on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

revoke execute on function fn_correo_pendiente(uuid), fn_validar_nombre(text, int), fn_perfil_desde_auth()
  from public, anon, authenticated;

-- Fotos: solo quien edita el catálogo puede subir o reemplazar. Desde la API
-- ya no se borran: las fotos anteriores se conservan para el histórico.
do $$
begin
  if to_regclass('storage.objects') is null then
    raise notice 'Storage no disponible (fuera de Supabase): se omiten las políticas de fotos.';
    return;
  end if;
  execute 'drop policy if exists "lotesmart fotos subir" on storage.objects';
  execute 'drop policy if exists "lotesmart fotos cambiar" on storage.objects';
  execute 'drop policy if exists "lotesmart fotos borrar" on storage.objects';
  execute $p$create policy "lotesmart fotos subir" on storage.objects for insert to authenticated
    with check (bucket_id = 'productos' and public.fn_tiene_permiso('catalogo.editar'))$p$;
  execute $p$create policy "lotesmart fotos cambiar" on storage.objects for update to authenticated
    using (bucket_id = 'productos' and public.fn_tiene_permiso('catalogo.editar'))
    with check (bucket_id = 'productos' and public.fn_tiene_permiso('catalogo.editar'))$p$;
end $$;

notify pgrst, 'reload schema';

-- ---------------------------------------------------------------------
-- Revisión recomendada (ejecútala aparte): cuentas sin correo confirmado
-- que ya quedaron ligadas a un usuario antes de esta actualización.
--   select u.email, u.nombre, u.creado_en
--     from public.usuario u join auth.users a on a.id = u.auth_id
--    where a.email_confirmed_at is null;
-- ---------------------------------------------------------------------
