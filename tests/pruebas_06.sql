-- =====================================================================
--  LoteSmart · Pruebas de la actualización 06
--  SOLO en una base de pruebas: crea, elimina y restaura registros, y el
--  histórico y la auditoría que genera ya no se pueden borrar.
--  Orden: lotesmart_supabase.sql → actualizacion_06 → este archivo.
-- =====================================================================
drop table if exists pg_temp.r;
create temp table r (n serial, prueba text, ok boolean, detalle text);
grant all on r to anon, authenticated;
grant usage on sequence r_n_seq to anon, authenticated;

create or replace function pg_temp.espera_error(p_prueba text, p_sql text, p_patron text default null) returns void language plpgsql as $$
begin
  begin
    execute p_sql;
    insert into r (prueba, ok, detalle) values (p_prueba, false, 'NO falló');
  exception when others then
    insert into r (prueba, ok, detalle) values (p_prueba, p_patron is null or sqlerrm ~* p_patron, sqlerrm);
  end;
end $$;
create or replace function pg_temp.espera(p_prueba text, p_cond boolean, p_det text default 'ok') returns void language sql as
$$ insert into r (prueba, ok, detalle) values (p_prueba, coalesce(p_cond, false), p_det) $$;

do $$
declare v_id int; v_cli int; v_prov int; v_lote int; v_venta bigint; v_h bigint; v_ver timestamptz; v_leche int;
  c_ana  text := '{"sub":"bbbbbbbb-0000-0000-0000-000000000001","email":"ana6@lotesmart.mx"}';
  c_vero text := '{"sub":"bbbbbbbb-0000-0000-0000-000000000002","email":"vero6@lotesmart.mx"}';
  c_alma text := '{"sub":"bbbbbbbb-0000-0000-0000-000000000003","email":"alma6@lotesmart.mx"}';
begin
  insert into usuario (auth_id, email, nombre, id_rol) values
    ('bbbbbbbb-0000-0000-0000-000000000001', 'ana6@lotesmart.mx',  'Ana Seis',  (select id_rol from rol where clave = 'ADMIN')),
    ('bbbbbbbb-0000-0000-0000-000000000002', 'vero6@lotesmart.mx', 'Vero Seis', (select id_rol from rol where clave = 'VENDEDOR')),
    ('bbbbbbbb-0000-0000-0000-000000000003', 'alma6@lotesmart.mx', 'Alma Seis', (select id_rol from rol where clave = 'ALMACEN'));
  select id_producto into v_leche from producto where sku = 'LEC-001';

  perform set_config('request.jwt.claims', c_ana, true);
  set local role authenticated;

  -- Histórico y restauración
  v_cli := cliente_guardar(null, 'Cliente Temporal', null, '938 000 1111', null, 'x');
  perform cliente_eliminar(v_cli, 'x', 'Captura duplicada');
  perform pg_temp.espera('Eliminar un cliente guarda copia completa con motivo y responsable',
    exists (select 1 from rpt_eliminados() where tabla = 'cliente' and id_registro = v_cli and motivo = 'Captura duplicada'
              and eliminado_por = 'Ana Seis' and datos ->> 'nombre' = 'Cliente Temporal' and datos ->> 'telefono' = '938 000 1111'));
  select id_historial into v_h from rpt_eliminados() where tabla = 'cliente' and id_registro = v_cli;
  perform restaurar_registro(v_h, 'x');
  perform pg_temp.espera('Restaurar recupera el cliente con el mismo ID',
    exists (select 1 from cliente where id_cliente = v_cli and nombre = 'Cliente Temporal'));
  perform pg_temp.espera('La restauración queda en el histórico y en la auditoría',
    exists (select 1 from rpt_eliminados() where id_historial = v_h and restaurado_por = 'Ana Seis')
    and exists (select 1 from v_auditoria where tabla = 'cliente' and id_registro = v_cli and accion = 'RESTAURACION'));
  perform pg_temp.espera_error('No se restaura dos veces', format($q$select restaurar_registro(%s, 'x')$q$, v_h), 'ya fue restaurado');

  v_prov := proveedor_guardar(null, 'PRU200101AB1', 'Proveedor de prueba', null, 'x');
  v_lote := lote_alta(v_leche, v_prov, 'HIST-1', fn_hoy() + 50, 10, 7, 'x');
  perform pg_temp.espera('El lote guarda quién lo registró', (select registrado_por from v_lote_detalle where id_lote = v_lote) = 'Ana Seis');
  perform lote_eliminar(v_lote, 'x', 'Error de captura');
  perform proveedor_eliminar(v_prov, 'x', 'Alta equivocada');
  select id_historial into v_h from rpt_eliminados() where tabla = 'lote' and id_registro = v_lote;
  perform pg_temp.espera_error('No se restaura un lote sin su proveedor', format($q$select restaurar_registro(%s, 'x')$q$, v_h), 'primero restaura');
  perform restaurar_registro((select id_historial from rpt_eliminados() where tabla = 'proveedor' and id_registro = v_prov), 'x');
  perform restaurar_registro(v_h, 'x');
  perform pg_temp.espera('Restaurar proveedor y después su lote',
    exists (select 1 from v_lote_detalle where id_lote = v_lote and codigo_lote = 'HIST-1' and cantidad_disponible = 10 and costo_unitario = 7));

  v_cli := cliente_guardar(null, 'Cliente Repetible', null, null, null, 'x');
  perform cliente_eliminar(v_cli, 'x', 'Prueba');
  perform cliente_guardar(null, 'Cliente Repetible', null, null, null, 'x');
  perform pg_temp.espera_error('Restaurar avisa si el nombre ya se volvió a usar',
    format($q$select restaurar_registro(%s, 'x')$q$, (select id_historial from rpt_eliminados() where tabla = 'cliente' and id_registro = v_cli)), 'ya existe');

  v_id := usuario_crear('pend6@lotesmart.mx', 'Pendiente Seis', (select id_rol from rol where clave = 'CONSULTA'), 'x');
  perform usuario_eliminar(v_id, 'x', 'Correo equivocado');
  perform pg_temp.espera('Eliminar un alta pendiente también va al histórico',
    exists (select 1 from rpt_eliminados() where tabla = 'usuario' and id_registro = v_id and motivo = 'Correo equivocado'));
  perform rol_permiso_cambiar((select id_rol from rol where clave = 'CONSULTA'), 'reportes.ver', false, 'x');
  perform pg_temp.espera('Retirar un permiso va al histórico', exists (select 1 from rpt_eliminados() where tabla = 'rol_permiso'));
  perform rol_permiso_cambiar((select id_rol from rol where clave = 'CONSULTA'), 'reportes.ver', true, 'x');

  v_id := unidad_guardar('BULTO', 'Bulto', 'x');
  perform unidad_modificar(v_id, 'bulto', 'Bulto grande', 'x');
  perform pg_temp.espera('Unidades: alta y modificación', exists (select 1 from unidad_medida where id_unidad = v_id and clave = 'BULTO' and nombre = 'Bulto grande'));
  perform unidad_eliminar(v_id, 'x', 'No se usa');
  perform pg_temp.espera('Unidades: la eliminación va al histórico', exists (select 1 from rpt_eliminados() where tabla = 'unidad_medida' and id_registro = v_id));
  perform pg_temp.espera_error('No se elimina una unidad en uso',
    $q$select unidad_eliminar((select id_unidad from unidad_medida where clave = 'LITRO'), 'x', 'x')$q$, 'usan esta unidad');
  perform pg_temp.espera_error('El histórico no es accesible directo desde la API', $q$select count(*) from historial.registro_eliminado$q$, 'permission denied');
  perform pg_temp.espera_error('Auditoría: las filas crudas no se leen directo', $q$select datos_antes from auditoria limit 1$q$, 'permission denied');

  reset role;
  perform pg_temp.espera_error('Ni el administrador de BD borra el histórico', $q$delete from historial.registro_eliminado$q$, 'no se puede');
  perform pg_temp.espera_error('Ni lo altera', $q$update historial.registro_eliminado set motivo = 'otro'$q$, 'no se puede');
  perform pg_temp.espera_error('Ni lo vacía', $q$truncate historial.registro_eliminado$q$, 'no se puede');
  perform pg_temp.espera_error('La auditoría no se borra', $q$delete from auditoria$q$, 'no se puede');
  perform pg_temp.espera_error('La auditoría no se altera', $q$update auditoria set usuario = 'otro'$q$, 'no se puede');
  perform pg_temp.espera_error('No se vacían las tablas de datos', $q$truncate movimiento$q$, 'No se permite');
  perform pg_temp.espera('Vista historial_cliente disponible', (select count(*) from historial.historial_cliente) >= 2);
  perform pg_temp.espera('La auditoría guarda antes y después completos',
    exists (select 1 from auditoria where tabla = 'unidad_medida' and accion = 'MODIFICACION'
             and datos_antes ->> 'nombre' = 'Bulto' and datos_despues ->> 'nombre' = 'Bulto grande' and auth_uid is not null));
  set local role authenticated;

  -- B1: motivo de 200 caracteres
  v_venta := venta_registrar(1, jsonb_build_array(jsonb_build_object('id_producto', v_leche, 'cantidad', 1)), 'x');
  perform venta_cancelar(v_venta, repeat('m', 200), 'x');
  perform pg_temp.espera('Cancelar con un motivo de 200 caracteres',
    (select estado from venta where id_venta = v_venta) = 'CANCELADA'
    and (select char_length(motivo_cancelacion) from venta where id_venta = v_venta) = 200);
  perform pg_temp.espera('La venta guarda el ID de quien la registró', (select usuario_uid from venta where id_venta = v_venta) = fn_uid());

  -- B2 y B5: caducados
  v_lote := lote_alta(v_leche, 1, 'CAD-SIN-MOV', fn_hoy() + 10, 5, 7, 'x');
  reset role;
  -- Simula el paso del tiempo: la fecha vence sin que nada recalcule el estado.
  alter table lote disable trigger trg_lote_bu;
  update lote set fecha_caducidad = fn_hoy() - 1 where id_lote = v_lote;
  alter table lote enable trigger trg_lote_bu;
  set local role authenticated;
  perform pg_temp.espera('Un caducado sin marcar ya no aparece como "en riesgo"',
    not exists (select 1 from v_lote_detalle where estado = 'VIGENTE' and fecha_caducidad < fn_hoy() and semaforo <> 'CADUCADO'));
  perform marcar_caducados();
  perform pg_temp.espera('El caducado automático firma como "sistema"',
    exists (select 1 from v_auditoria where tabla = 'lote' and id_registro = v_lote and usuario = 'sistema' and auth_uid is null));
  perform pg_temp.espera('Después, las acciones vuelven a firmar con el usuario', fn_usuario() = 'Ana Seis');
  -- Un lote con movimientos que ya caducó
  perform registrar_merma((select id_lote from lote where codigo_lote = 'SO-4410'), 1, 'prueba', 'x');
  perform pg_temp.espera_error('Un caducado con movimientos no revive cambiando la fecha',
    $q$select lote_modificar(l.id_lote, l.id_producto, l.id_proveedor, l.codigo_lote, fn_hoy() + 90, l.cantidad_inicial, null, 'x')
         from v_lote_detalle l where codigo_lote = 'SO-4410'$q$, 'ya caducó');
  perform lote_modificar(l.id_lote, l.id_producto, l.id_proveedor, l.codigo_lote, fn_hoy() + 90, l.cantidad_inicial, null, 'x')
     from v_lote_detalle l where l.id_lote = v_lote;
  perform pg_temp.espera('Un error de captura sin movimientos sí se corrige (y conserva el costo)',
    exists (select 1 from v_lote_detalle where id_lote = v_lote and estado = 'VIGENTE' and costo_unitario = 7));

  -- C3: edición simultánea
  select actualizado_en into v_ver from v_cliente where id_cliente = 1;
  perform cliente_guardar(1, 'Tienda La Esperanza', 'TES120405HT1', '938 381 2299', 'compras@laesperanza.mx', 'x', v_ver);
  perform pg_temp.espera_error('Edición con versión antigua se rechaza',
    format($q$select cliente_guardar(1, 'Tienda La Esperanza', 'TES120405HT1', '938 381 0000', null, 'x', %L)$q$, v_ver), 'Otra persona');
  select actualizado_en into v_ver from v_lote_detalle where codigo_lote = 'PA-77901';
  perform venta_registrar(1, jsonb_build_array(jsonb_build_object('id_producto', (select id_producto from producto where sku = 'ARR-1KG'), 'cantidad', 1)), 'x');
  perform pg_temp.espera('Vender no cambia la versión de edición del lote',
    (select actualizado_en from v_lote_detalle where codigo_lote = 'PA-77901') = v_ver);

  -- C4 y B6
  perform pg_temp.espera_error('Cliente duplicado con otras mayúsculas', $q$select cliente_guardar(null, 'TIENDA LA ESPERANZA', null, null, null, 'x')$q$, 'Ya existe');
  perform pg_temp.espera_error('Teléfono con letras', $q$select cliente_guardar(null, 'Cliente Tel', null, 'abc12345', null, 'x')$q$, 'teléfono');
  perform pg_temp.espera_error('RFC con fecha imposible', $q$select cliente_guardar(null, 'Cliente Rfc', 'ABC991345AB1', null, null, 'x')$q$, 'RFC');
  perform pg_temp.espera_error('Baja de un registro inexistente', $q$select producto_baja(999999, 'x')$q$, 'no existe');
  perform pg_temp.espera_error('Bloquear un lote inexistente', $q$select lote_bloquear(999999, 'x', 'x')$q$, 'no existe');
  perform pg_temp.espera_error('Eliminar un registro inexistente', $q$select cliente_eliminar(999999, 'x', 'x')$q$, 'no existe');

  -- S5 y B7
  perform pg_temp.espera_error('No se puede usar el nombre de otra persona', $q$select mi_nombre('  vero seis ')$q$, 'otro usuario');
  perform pg_temp.espera_error('No se puede firmar como "sistema"', $q$select mi_nombre('Sistema')$q$, 'reservado');
  v_id := usuario_crear('admin.pend@lotesmart.mx', 'Admin Pendiente', (select id_rol from rol where clave = 'ADMIN'), 'x');
  reset role;
  update usuario set activo = false where id_rol = (select id_rol from rol where clave = 'ADMIN') and auth_id is not null and email <> 'ana6@lotesmart.mx';
  set local role authenticated;
  perform pg_temp.espera_error('Un administrador pendiente no cuenta como administrador',
    format($q$select usuario_actualizar(%s, 'Ana Seis', %s, true, 'x')$q$,
      (select id_usuario from usuario where email = 'ana6@lotesmart.mx'), (select id_rol from rol where clave = 'CONSULTA')), 'al menos un administrador');

  -- S6: costos y márgenes
  perform pg_temp.espera('Administrador ve costos y márgenes',
    (select costo_unitario from v_lote_detalle where codigo_lote = 'PA-77901') is not null
    and (select margen_bruto from v_venta_resumen where id_venta = 1) is not null);
  perform set_config('request.jwt.claims', c_alma, true);
  perform pg_temp.espera('Almacén ve costos', (select costo_unitario from v_lote_detalle where codigo_lote = 'PA-77901') is not null);
  perform set_config('request.jwt.claims', c_vero, true);
  perform pg_temp.espera('Vendedor no ve costo ni valor del lote',
    (select costo_unitario is null and valor_existencia is null from v_lote_detalle where codigo_lote = 'PA-77901'));
  perform pg_temp.espera('Vendedor no ve márgenes', (select bool_and(margen_bruto is null) from v_venta_resumen));
  perform pg_temp.espera('Vendedor no ve costos en reportes',
    (select bool_and(costo is null and margen is null) from rpt_ventas(fn_hoy() - 30, fn_hoy()))
    and (select bool_and(valor_vigente is null and valor_en_riesgo is null) from rpt_inventario())
    and (select bool_and(valor is null and costo_unitario is null) from rpt_por_caducar(365)));
  perform pg_temp.espera_error('Vendedor no lee la columna de costo directo', $q$select costo_unitario from lote limit 1$q$, 'permission denied');
  perform pg_temp.espera('fn_costo no entrega el costo sin permiso', fn_costo(1) is null);
  perform pg_temp.espera_error('Vendedor no ve el histórico', $q$select * from rpt_eliminados()$q$, 'permiso');
  perform pg_temp.espera_error('Vendedor no restaura', $q$select restaurar_registro(1, 'x')$q$, 'permiso');

  -- Reportes
  perform set_config('request.jwt.claims', c_ana, true);
  perform pg_temp.espera('Reporte de bajas y cancelaciones',
    exists (select 1 from rpt_bajas(fn_hoy(), fn_hoy()) where accion = 'CANCELACION')
    and exists (select 1 from rpt_bajas(fn_hoy(), fn_hoy()) where accion = 'ELIMINACION' and detalle like 'motivo: %'));
  perform pg_temp.espera('El kardex muestra quién registró la entrada',
    exists (select 1 from rpt_kardex(fn_hoy() - 1, fn_hoy()) where concepto = 'ENTRADA' and usuario = 'Ana Seis'));
  perform pg_temp.espera('Los filtros por fecha incluyen las ventas de hoy',
    (select count(*) from rpt_ventas(fn_hoy(), fn_hoy(), true)) = (select count(*) from venta)
    and (select sum(ventas) from rpt_ventas_dia(fn_hoy(), fn_hoy())) = (select count(*) from venta where estado = 'REGISTRADA'));
end $$;

select n, case when ok then 'APROBADA' else 'FALLÓ' end as estado, prueba, left(detalle, 140) as detalle
  from r order by n;
select count(*) filter (where ok) || ' de ' || count(*) || ' aprobadas' as resultado from r;
