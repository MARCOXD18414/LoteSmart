<p align="center">
  <img src="docs/banner.svg" alt="LoteSmart: primero sale lo que vence antes" width="100%">
</p>

<p align="center">
  <a href="https://lotesmart.onrender.com"><img alt="Demo en vivo" src="https://img.shields.io/badge/demo-lotesmart.onrender.com-0B8468?style=for-the-badge"></a>
  <img alt="Supabase" src="https://img.shields.io/badge/Supabase-Auth%20%C2%B7%20Storage%20%C2%B7%20API-3ECF8E?style=for-the-badge&logo=supabase&logoColor=white">
  <img alt="PostgreSQL" src="https://img.shields.io/badge/PostgreSQL-3FN%20%C2%B7%20RLS-336791?style=for-the-badge&logo=postgresql&logoColor=white">
  <img alt="Pruebas" src="https://img.shields.io/badge/pruebas%20SQL-57%2F57%20%C2%B7%2053%2F53-1E7B45?style=for-the-badge">
  <img alt="Versión" src="https://img.shields.io/badge/versi%C3%B3n-2.0-C98A12?style=for-the-badge">
</p>

<p align="center">
  <b><a href="https://lotesmart.onrender.com">Abrir la app</a></b> ·
  <a href="#instalación-paso-a-paso">Instalación</a> ·
  <a href="#cómo-funciona-fefo">Cómo funciona FEFO</a> ·
  <a href="#base-de-datos">Base de datos</a> ·
  <a href="#roles-y-permisos">Roles</a> ·
  <a href="#novedades-de-la-versión-20">Novedades 2.0</a>
</p>

---

## ¿Qué es LoteSmart?

**LoteSmart** es un sistema de inventario para negocios que venden productos con fecha de caducidad: abarrotes, lácteos, farmacias, cocinas. En lugar de contar "cuántas piezas hay", controla **cada lote** que entra, con su proveedor, su costo y su fecha de caducidad.

Con esa información resuelve tres problemas que en papel o en Excel son difíciles:

| Problema | Cómo lo resuelve LoteSmart |
|---|---|
| Se vende primero lo que llegó al último y lo viejo se echa a perder | Cada venta se surte sola con **FEFO** (*First Expired, First Out*): sale primero el lote que vence antes. |
| Nadie sabe cuánto dinero está por caducar | El **tablero** muestra el valor en riesgo, lo que ya no se puede vender y un semáforo por lote. |
| Hay un retiro sanitario y no se sabe a quién se le vendió | La **trazabilidad** dice en segundos qué clientes recibieron cada lote, con su teléfono. |

Es la versión web del documento técnico de LoteSmart (originalmente Java + MySQL), ahora con **PostgreSQL en Supabase** y publicada en **Render**.

<p align="center">
  <img src="docs/img/tablero.webp" alt="Tablero de caducidad de LoteSmart" width="92%">
</p>

---

## Novedades de la versión 2.0

| | Qué cambió |
|---|---|
| 🗂️ **Histórico de eliminados** | Todo lo que se elimina se guarda antes completo (quién, cuándo y por qué) y se puede **restaurar** desde la nueva pantalla **Histórico**. |
| 💰 **Costos protegidos** | Nuevo permiso **Ver costos**: sin él no se ven costos de compra, márgenes ni valor del inventario. Un Vendedor ya no los ve. |
| 🔐 **Alta de cuentas en el servidor** | La función `crear-usuario` (Supabase Edge Function) crea las cuentas que da de alta el administrador, así se puede **cerrar el registro público**. |
| 🔑 **Contraseña temporal** | Quien entra por primera vez con una contraseña temporal debe cambiarla. |
| 🧾 **Comprobante de venta** | Cada venta tiene un comprobante interno (no fiscal) para imprimir o guardar como PDF. |
| 📊 **11 reportes** | Se suman *Existencias por lote*, *Productos por reordenar* y *Bajas, cancelaciones y eliminados*. Los resultados se filtran antes de exportar. |
| 🛡️ **Más validaciones** | Teléfono y fecha dentro del RFC, nombres de firma únicos y aviso si **otra persona modificó el registro** mientras lo editabas. |
| 📜 **Auditoría inmutable** | Guarda el antes y el después completos de cada cambio y no se puede modificar ni borrar, ni siquiera desde SQL. |

---

## Contenido

- [Novedades de la versión 2.0](#novedades-de-la-versión-20)
- [Funciones](#funciones)
- [Cómo funciona FEFO](#cómo-funciona-fefo)
- [Roles y permisos](#roles-y-permisos)
- [Arquitectura](#arquitectura)
- [Base de datos](#base-de-datos)
- [Histórico de eliminados](#histórico-de-eliminados)
- [Seguridad](#seguridad)
- [Instalación paso a paso](#instalación-paso-a-paso)
- [Actualizaciones de la base de datos](#actualizaciones-de-la-base-de-datos)
- [Pruebas](#pruebas)
- [Estructura del proyecto](#estructura-del-proyecto)
- [Preguntas frecuentes](#preguntas-frecuentes)

---

## Funciones

### Operación diaria

| | |
|---|---|
| <img src="docs/img/ventas_fefo.webp" alt="Ventas con simulación FEFO"> | **Ventas con FEFO**<br>Armas el carrito, pulsas **Simular FEFO** y ves de qué lote sale cada unidad antes de registrar. La venta se guarda completa o no se guarda (transacción). Una venta no se edita: se **cancela con motivo** y cada unidad regresa al lote exacto del que salió. Cada venta tiene su **comprobante imprimible**. |
| <img src="docs/img/lotes.webp" alt="Lotes con semáforo de caducidad"> | **Lotes**<br>Cada entrada de mercancía es un lote con código, caducidad, cantidad y costo. Semáforo: **rojo** < 30 días, **amarillo** 30–60, **verde** > 60, más caducados, agotados y bloqueados. Desde aquí registras **mermas**, **ajustes** por conteo físico, **bloqueos** por retiro sanitario y **Reabastecer**, que llena solo el proveedor y el costo de la última entrada. |

### Catálogos (altas, bajas, modificaciones, listado y consulta)

- **Productos:** SKU, unidad de medida, precio, stock mínimo para la alerta de reorden, **vida útil mínima para vender** y **foto**. Botón **Recibir** para registrar mercancía nueva sin volver a capturar todo.
- **Proveedores:** RFC validado, razón social y teléfono.
- **Clientes:** nombre, RFC opcional, teléfono y correo.
- **Unidades de medida:** alta, cambio y eliminación (si ningún producto las usa).
- Las bajas son **lógicas** y reversibles. Un registro con historial no se borra: se da de baja.
- Lo que sí se elimina (por ejemplo, una captura errónea) pide un **motivo** y va al [histórico](#histórico-de-eliminados), de donde se puede restaurar.
- Si dos personas editan el mismo registro a la vez, el segundo en guardar recibe un aviso en lugar de sobrescribir el cambio del primero.

### Análisis y control

| | |
|---|---|
| <img src="docs/img/reportes.webp" alt="Reporteador"> | **Reporteador** con 11 reportes, periodo libre, totales, gráfica, filtro del resultado, **Exportar CSV** (Excel) e **Imprimir / PDF**: ventas del periodo, ventas por producto, ventas por cliente, inventario valorizado, lotes por caducar, mermas y ajustes, entradas por proveedor, kárdex con saldo acumulado, existencias por lote, productos por reordenar y bajas, cancelaciones y eliminados. Costos y márgenes solo aparecen con el permiso **Ver costos**. |
| <img src="docs/img/trazabilidad.webp" alt="Trazabilidad por lote"> | **Trazabilidad** eligiendo producto y lote de una lista: a qué clientes llegó, cuántas unidades, con qué folio y teléfono. También al revés: qué lotes recibió un cliente. Se puede exportar a CSV e imprimir. |
| <img src="docs/img/auditoria.webp" alt="Auditoría"> | **Auditoría automática**: cada alta, cambio, baja, cancelación, eliminación y restauración queda registrada con usuario y hora, con el antes y el después de cada campo. Nadie la puede editar ni borrar. Junto a ella está el **Histórico** de eliminados, con botón **Restaurar**. |
| <img src="docs/img/usuarios.webp" alt="Usuarios y permisos"> | **Usuarios y permisos**: el administrador da de alta a cada persona, le asigna un rol, la desactiva y decide con casillas qué puede hacer cada rol. |

### En cualquier pantalla

<img align="right" src="docs/img/movil.webp" alt="LoteSmart en el celular, modo oscuro" width="300">

- **Inicio de sesión** con correo y contraseña (Supabase Auth), recuperación de contraseña y **Mi cuenta** para cambiar nombre y contraseña. Con una contraseña temporal, la app pide cambiarla al entrar.
- Funciona en **computadora y celular**, en modo **claro y oscuro**.
- **Un solo archivo** (`index.html`): no hay que instalar nada ni compilar.
- Mensajes de error claros en español, por ejemplo: *"Existencia insuficiente de Paracetamol: se pidieron 90, hay 80 vendibles"*.

<br clear="right">

---

## Cómo funciona FEFO

Cuando se registra una venta, la base de datos busca los lotes **vigentes** del producto, los ordena por **fecha de caducidad** y va tomando unidades del primero hasta completar la cantidad. Los lotes se bloquean mientras se surte (`FOR UPDATE`), así dos ventas al mismo tiempo nunca venden la misma unidad.

```mermaid
flowchart LR
    A["Venta: 50 L de leche"] --> B{"Lotes vigentes<br/>ordenados por caducidad"}
    B --> C["LG-2410-B<br/>vence en 14 días<br/>toma 35 (todo)"]
    B --> D["LG-2411-C<br/>vence en 45 días<br/>toma 15"]
    C --> E["2 movimientos de salida<br/>ligados a la venta"]
    D --> E
    E --> F["LG-2410-B queda AGOTADO<br/>LG-2411-C queda con 85"]
```

Reglas que aplica en cada venta:

- **Se saltan** los lotes caducados, bloqueados o agotados.
- **Vida útil mínima:** si un producto exige, por ejemplo, 30 días de vida, un lote que vence en 25 ya no se vende. Ejemplo de los datos de prueba: hay 200 cajas de Paracetamol, pero solo **80 vendibles**; pedir 90 se rechaza.
- **Todo o nada:** si un producto del carrito no alcanza, la venta completa se rechaza y no se mueve ninguna existencia.
- **Cancelar** una venta genera una devolución por cada lote usado: las unidades vuelven exactamente a donde estaban.

---

## Roles y permisos

Solo los **administradores** dan de alta usuarios (**Usuarios y permisos → Nuevo usuario**: nombre, correo, rol y contraseña temporal). La cuenta la crea la función de servidor `crear-usuario`, ya confirmada, y la persona debe cambiar su contraseña al entrar por primera vez. La pantalla de inicio no tiene "Crear cuenta", y una cuenta que alguien registre por fuera no recibe acceso.

| Permiso | Administrador | Almacén | Vendedor | Consulta |
|---|:-:|:-:|:-:|:-:|
| Tablero de caducidad y valor en riesgo | ✅ | | | |
| Productos y proveedores (alta, cambios, baja) | ✅ | ✅ | | |
| Clientes (alta, cambios, baja) | ✅ | | ✅ | |
| Entradas de lotes, correcciones y bloqueos | ✅ | ✅ | | |
| Mermas y ajustes | ✅ | ✅ | | |
| Registrar ventas | ✅ | | ✅ | |
| Cancelar ventas | ✅ | | | |
| Eliminar registros (van al histórico) y restaurarlos | ✅ | | | |
| Ver costos, márgenes y valor del inventario | ✅ | ✅ | | |
| Reportes | ✅ | ✅ | ✅ | ✅ |
| Auditoría e Histórico | ✅ | | | |
| Usuarios y permisos | ✅ | | | |

- Todos pueden **consultar** catálogos, lotes, ventas y trazabilidad.
- Cada rol ve en el menú solo lo que puede usar y entra directo a su primera pantalla (el Vendedor llega a Ventas).
- Los permisos de cada rol se cambian con casillas, sin tocar código.
- Siempre debe quedar al menos un administrador activo que ya pueda entrar.
- Cada persona firma con un nombre único: nadie puede usar el nombre de otro ni nombres reservados como "sistema".

---

## Arquitectura

```mermaid
flowchart LR
    subgraph Navegador
        APP["index.html<br/>HTML + CSS + JavaScript"]
    end
    RENDER["Render<br/>sitio estático"] -->|entrega la app| APP
    APP -->|inicio de sesión| AUTH["Supabase Auth"]
    APP -->|consultas y funciones RPC| API["API REST de Supabase<br/>(PostgREST)"]
    APP -->|fotos de productos| STO["Supabase Storage"]
    APP -->|alta de cuentas| FN["Edge Function<br/>crear-usuario"]
    FN -->|cuenta confirmada| AUTH
    API --> DB[("PostgreSQL<br/>tablas · triggers · vistas<br/>funciones · RLS")]
    DB --- HIS[("Esquema historial<br/>eliminados")]
    AUTH -.->|perfil y rol| DB
```

| Capa | Tecnología | Por qué |
|---|---|---|
| Interfaz | HTML, CSS y JavaScript sin frameworks | Un solo archivo, carga rápido y se publica en cualquier hosting. |
| Datos y reglas | PostgreSQL en Supabase | Las reglas de negocio viven en la base de datos: valen aunque alguien use SQL directo. |
| API | PostgREST de Supabase | Lecturas con vistas y escrituras con funciones RPC, sin servidor propio. |
| Sesiones | Supabase Auth | Correo y contraseña, recuperación por correo, tokens que se renuevan solos. |
| Fotos | Supabase Storage | Bucket público `productos`; la app reduce cada foto a 800 px antes de subirla. Solo quien edita el catálogo puede subirlas o cambiarlas. |
| Alta de cuentas | Supabase Edge Function | `crear-usuario` crea la cuenta en el servidor, así se puede cerrar el registro público. La clave `service_role` nunca llega al navegador. |
| Publicación | Render (sitio estático) | Gratis, se actualiza solo con cada cambio en `main`. |

---

## Base de datos

Diseño en **tercera forma normal (3FN)**. Cada catálogo vive en su tabla y los totales se **calculan**, no se guardan.

```mermaid
erDiagram
    UNIDAD_MEDIDA ||--o{ PRODUCTO : mide
    PRODUCTO ||--o{ LOTE : "se recibe en"
    PROVEEDOR ||--o{ LOTE : entrega
    LOTE ||--o{ MOVIMIENTO : registra
    CLIENTE ||--o{ VENTA : compra
    VENTA |o--o{ MOVIMIENTO : "se surte con"
    ROL ||--o{ USUARIO : tiene
    ROL ||--o{ ROL_PERMISO : concede
    PERMISO ||--o{ ROL_PERMISO : "se asigna en"

    PRODUCTO {
        int id_producto PK
        varchar sku UK
        varchar nombre
        numeric precio_venta
        int stock_minimo
        int dias_minimos_venta
        boolean activo
    }
    LOTE {
        int id_lote PK
        varchar codigo_lote
        date fecha_caducidad
        int cantidad_inicial
        int cantidad_disponible
        numeric costo_unitario
        enum estado
    }
    MOVIMIENTO {
        bigint id_movimiento PK
        enum tipo
        int cantidad
        numeric precio_unitario
        varchar motivo
        varchar usuario
    }
    VENTA {
        bigint id_venta PK
        timestamptz fecha
        enum estado
        varchar motivo_cancelacion
    }
    USUARIO {
        int id_usuario PK
        uuid auth_id UK
        varchar email UK
        varchar nombre
        boolean activo
    }
```

**Decisiones de normalización respecto al modelo original:**

- **cliente** es una tabla propia (antes era texto libre en la venta y el mismo cliente aparecía escrito de varias formas).
- **unidad_medida** es un catálogo (antes era texto libre).
- **El total de la venta no se guarda:** se calcula en la vista `v_venta_resumen` a partir de sus movimientos, así nunca puede descuadrar.
- `lote.cantidad_disponible` es la única redundancia, y es **controlada**: solo la cambia un trigger a partir de los movimientos; nadie la puede escribir a mano.
- Roles y permisos en tablas (`rol`, `permiso`, `rol_permiso`, `usuario`), no en el código.
- El **histórico de eliminados** vive en su propio esquema (`historial.registro_eliminado`), fuera de la API.

<details>
<summary><b>Reglas de negocio que cumple la base de datos</b></summary>

<br>

| Regla | Cómo se garantiza |
|---|---|
| Despacho FEFO con vida útil mínima | Función `fn_fefo_asignar` con `FOR UPDATE` |
| Venta completa o nada | Una sola transacción en `venta_registrar` |
| Solo se vende de lotes vigentes y no vencidos | Trigger antes de insertar el movimiento |
| La existencia nunca es negativa ni mayor a lo recibido | `CHECK (cantidad_disponible BETWEEN 0 AND cantidad_inicial)` |
| La existencia no se edita a mano | Trigger que solo permite cambios desde movimientos |
| Lote nuevo con caducidad futura, producto y proveedor activos | Trigger antes de insertar el lote |
| Cantidad, costo y producto de un lote solo se corrigen si no tiene movimientos | Trigger antes de actualizar el lote |
| Los movimientos no se editan ni se borran | Triggers que lo rechazan |
| Las ventas no se borran; se cancelan una vez, con motivo | Triggers y `CHECK` en venta |
| Cancelar devuelve cada unidad a su lote | Movimientos `DEVOLUCION` en `venta_cancelar` |
| Mermas y ajustes llevan motivo | Trigger del movimiento |
| Lotes vencidos pasan a CADUCADO | `marcar_caducados()`, al entrar a la app (opcional: cada noche con `pg_cron`) |
| Códigos únicos (SKU, RFC, lote por producto) | Restricciones `UNIQUE` |
| Catálogos con historial no se borran | Triggers antes de eliminar + bajas lógicas |
| Todo queda auditado, con el antes y el después | Trigger genérico `trg_auditar` en cada tabla |
| La auditoría no se modifica ni se borra | Trigger `trg_aud_inmutable` |
| Lo eliminado se guarda antes en el histórico | Trigger `zz_archivar`, en la misma transacción |
| Ninguna tabla se puede vaciar con `TRUNCATE` | Trigger `trg_sin_truncate` |
| Un lote caducado con movimientos no "revive" cambiando la fecha | Trigger antes de actualizar el lote |
| Nadie sobrescribe el cambio de otra persona | Versión `actualizado_en` + `fn_exigir_version` |
| Teléfono válido y fecha real dentro del RFC | Trigger `trg_validar_contacto` |
| Costos y márgenes solo con permiso | `fn_costo()` y permisos por columna en `lote` |
| Cada operación revisa el permiso del rol | `fn_exigir()` al inicio de cada función |

</details>

---

## Histórico de eliminados

Eliminar un producto, proveedor, cliente, lote, unidad, alta pendiente o permiso guarda **antes** una copia completa en `historial.registro_eliminado`: quién, cuándo y por qué. Lo hace un trigger en la misma transacción, así que si la copia falla, el registro no se borra.

```mermaid
flowchart LR
    A["Eliminar<br/>(con motivo)"] --> B["Trigger zz_archivar<br/>copia la fila completa"]
    B --> C[("historial.<br/>registro_eliminado")]
    C -->|Restaurar| D["El registro vuelve<br/>con su mismo id"]
    C -.->|consulta y exporta| E["Pantalla Histórico"]
```

- La pantalla **Histórico** (Administrador) lo consulta, lo exporta y **restaura** con un clic.
- El esquema `historial` no está expuesto en la API y no se puede modificar ni borrar.
- En el SQL Editor hay vistas por tabla, por ejemplo `historial.historial_producto`.
- No sustituye a los respaldos.

---

## Seguridad

- **Sin sesión no se ve nada:** el rol anónimo de Supabase no tiene permisos.
- **RLS activado** en todas las tablas: con sesión se puede leer; un usuario **desactivado** ya no ve ni registra nada.
- **Nadie escribe directo en las tablas:** todas las altas, cambios y ventas pasan por funciones que validan el permiso del rol y firman la operación.
- **La firma no se puede falsificar:** el nombre que queda en ventas y auditoría sale del perfil del usuario con sesión, no de lo que envíe el navegador.
- **Costos protegidos:** sin el permiso *Ver costos*, la base de datos devuelve vacíos los costos, márgenes y valores; la columna de costo no se puede leer directo.
- **Cuentas:** una cuenta solo se liga a su alta con el **correo confirmado**. Las altas del administrador pasan por la función de servidor `crear-usuario`, que revisa en la base de datos que quien llama pueda administrar usuarios.
- **Fotos:** solo quien edita el catálogo puede subirlas o reemplazarlas, y desde la app ya no se borran.
- La clave que va en `index.html` es la **publishable / anon**, que es pública por diseño. **Nunca** pongas ahí la clave `secret` / `service_role`.

---

## Instalación paso a paso

> Tiempo aproximado: 10 minutos. Solo necesitas una cuenta gratuita de Supabase y otra de Render.

### 1. Base de datos en Supabase

1. Crea un proyecto en [supabase.com](https://supabase.com).
2. Abre **SQL Editor → New query**, pega todo [`sql/lotesmart_supabase.sql`](sql/lotesmart_supabase.sql) y pulsa **Run**.
   Esto crea las tablas, reglas, reportes, roles y datos de prueba.
   > ⚠️ Ese script **borra y recrea** las tablas de LoteSmart si lo vuelves a ejecutar. **Nunca** lo uses sobre datos reales. Para actualizar una instalación que ya tiene datos, usa las [actualizaciones](#actualizaciones-de-la-base-de-datos).

   Después ejecuta [`sql/actualizacion_06_seguridad_historial.sql`](sql/actualizacion_06_seguridad_historial.sql): la app 2.0 la necesita.
3. Crea **tu usuario administrador** en **Authentication → Users → Add user → Create new user**, con correo, contraseña y la casilla *Auto Confirm User*. La primera cuenta de la instalación queda como **Administrador**.
4. En **Project Settings → API** copia la **Project URL** y la clave **publishable** (o *anon public*).

### 2. Conectar la app

Abre `index.html` y escribe tus datos al inicio del `<script>`:

```js
const CONFIG = {
  url: "https://TU-PROYECTO.supabase.co",
  anonKey: "sb_publishable_..."
};
```

Si los dejas vacíos, la app los pide la primera vez que se abre.

### 3. Publicar en Render

1. Sube el proyecto a un repositorio de GitHub.
2. En [Render](https://dashboard.render.com): **New → Blueprint →** elige el repositorio **→ Deploy Blueprint**.
   El archivo [`render.yaml`](render.yaml) crea un sitio estático gratuito que se actualiza solo con cada cambio en `main`.
3. Copia el link que te da Render (por ejemplo `https://lotesmart.onrender.com`) y pégalo en Supabase → **Authentication → URL Configuration → Site URL**, y en **Redirect URLs** agrega el mismo link con `/**` al final. Así funcionan los correos de confirmación y de recuperar contraseña.

### 4. Desplegar la función crear-usuario

En Supabase → **Edge Functions → Deploy a new function → Via Editor**, ponle el nombre exacto **`crear-usuario`**, pega [`supabase/functions/crear-usuario/index.ts`](supabase/functions/crear-usuario/index.ts) y despliega. `SUPABASE_URL`, `SUPABASE_ANON_KEY` y `SUPABASE_SERVICE_ROLE_KEY` ya existen en el servidor: no hay que configurar nada más.

### 5. Dar de alta al equipo

Entra como administrador y ve a **Usuarios y permisos → Nuevo usuario**. La app te muestra los datos de acceso para compartirlos; la persona cambia su contraseña al entrar por primera vez.

> 💡 Cuando compruebes que el alta funciona con `crear-usuario` (en **Edge Functions → crear-usuario → Logs** debe aparecer la llamada), desactiva **Authentication → Sign In / Providers → Allow new users to sign up** y deja activo *Confirm email*. Si la función no está desplegada, la app usa el registro público para crear la cuenta, y entonces ese registro debe seguir abierto.

---

## Actualizaciones de la base de datos

Si instalaste una versión anterior y ya tienes datos, **haz un respaldo** y ejecuta en orden las actualizaciones que te falten. **Ninguna borra datos** y todas se pueden volver a ejecutar sin problema.

| Archivo | Qué agrega |
|---|---|
| [`actualizacion_01_auditoria.sql`](sql/actualizacion_01_auditoria.sql) | Auditoría legible (campo: valor en lugar de JSON). |
| [`actualizacion_02_imagenes.sql`](sql/actualizacion_02_imagenes.sql) | Fotos de productos: columna, función y bucket de Storage. |
| [`actualizacion_03_roles.sql`](sql/actualizacion_03_roles.sql) | Roles de usuario y permisos. |
| [`actualizacion_04_tablero.sql`](sql/actualizacion_04_tablero.sql) | El tablero solo lo ve el Administrador. |
| [`actualizacion_05_alta_usuarios.sql`](sql/actualizacion_05_alta_usuarios.sql) | Solo los administradores dan de alta usuarios. |
| [`actualizacion_06_seguridad_historial.sql`](sql/actualizacion_06_seguridad_historial.sql) | **Versión 2.0:** histórico de eliminados con restauración, permiso de costos, auditoría inmutable, reportes nuevos y validaciones. **Va siempre al final.** |

Orden para pasar a la 2.0: **1)** respaldo, **2)** actualización 06, **3)** publicar el `index.html` nuevo (no funciona sin la 06), **4)** desplegar `crear-usuario`, **5)** probar un alta y cerrar el registro público.

> ⚠️ Si vuelves a ejecutar una actualización anterior (sobre todo la 02 o la 03), ejecuta otra vez la 06.

---

## Pruebas

| Archivo | Qué prueba | Resultado esperado |
|---|---|---|
| [`tests/pruebas.sql`](tests/pruebas.sql) | Reglas de negocio, FEFO, cancelaciones, seguridad, roles, alta de usuarios y reportes | `57 de 57 aprobadas` |
| [`tests/pruebas_06.sql`](tests/pruebas_06.sql) | Actualización 06: histórico y restauración, costos, auditoría, validaciones y reportes nuevos | `53 de 53 aprobadas` |

> ⚠️ Las pruebas **modifican datos**. Ejecútalas solo en un **proyecto de pruebas**, nunca en el de producción, y al terminar vuelve a ejecutar `lotesmart_supabase.sql` y la 06 en ese proyecto de pruebas.

---

## Estructura del proyecto

```
LoteSmart/
├── index.html                       # La aplicación completa (interfaz y lógica)
├── render.yaml                      # Publicación en Render como sitio estático
├── sql/
│   ├── lotesmart_supabase.sql       # Instalación completa de la base de datos
│   ├── actualizacion_01 … 05.sql    # Actualizaciones que no borran datos
│   └── actualizacion_06_seguridad_historial.sql  # Versión 2.0 (va al final)
├── supabase/
│   └── functions/crear-usuario/
│       └── index.ts                 # Edge Function para crear cuentas
├── tests/
│   ├── pruebas.sql                  # 57 pruebas automáticas
│   └── pruebas_06.sql               # 53 pruebas de la actualización 06
└── docs/
    ├── banner.svg                   # Encabezado de este README
    └── img/                         # Capturas de pantalla
```

---

## Preguntas frecuentes

<details>
<summary><b>¿Por qué no puedo editar la existencia de un lote?</b></summary>
<br>
Para que el inventario siempre cuadre con su historial. La existencia solo cambia con ventas, mermas, ajustes y devoluciones, y cada uno queda registrado con usuario, hora y motivo. Si el conteo físico no coincide, usa <b>Ajuste</b>.
</details>

<details>
<summary><b>Me volvió a llegar un producto que se había agotado. ¿Lo doy de alta otra vez?</b></summary>
<br>
No. En <b>Productos</b> pulsa <b>Recibir</b>, o en <b>Lotes</b> pulsa <b>Reabastecer</b>. El proveedor y el costo se llenan solos con los de la última entrada; solo escribes el código del lote nuevo, su caducidad y la cantidad. Se crea un lote nuevo porque cada lote tiene su propia caducidad.
</details>

<details>
<summary><b>¿Qué pasa si cancelo una venta?</b></summary>
<br>
La venta queda marcada como cancelada con su motivo (no se borra) y cada unidad regresa al lote exacto del que salió. En trazabilidad aparece en gris.
</details>

<details>
<summary><b>¿Por qué el stock de un producto bajó si no hubo ventas?</b></summary>
<br>
El "stock vigente" solo cuenta lotes que se pueden vender. Si un lote caducó o se bloqueó, deja de contarse aunque las unidades sigan en bodega. Esas unidades aparecen en el tablero como "valor no vendible".
</details>

<details>
<summary><b>Alguien creó una cuenta por su lado y no puede entrar.</b></summary>
<br>
Es lo esperado: solo entra quien dio de alta un administrador. Dale de alta en <b>Usuarios y permisos → Nuevo usuario</b> con el mismo correo y su cuenta quedará ligada.
</details>

<details>
<summary><b>Eliminé algo por error. ¿Lo puedo recuperar?</b></summary>
<br>
Sí. Un administrador entra a <b>Histórico</b>, busca el registro y pulsa <b>Restaurar</b>: vuelve con su mismo id. Si dependía de otro registro que también se eliminó (por ejemplo, un lote de un producto eliminado), primero restaura el producto.
</details>

<details>
<summary><b>¿Por qué un Vendedor no ve costos ni márgenes?</b></summary>
<br>
Desde la 2.0 los costos de compra, márgenes y valor del inventario requieren el permiso <b>Ver costos</b>, que de inicio tienen el Administrador y Almacén. Se puede conceder a otro rol con su casilla en <b>Usuarios y permisos</b>.
</details>

<details>
<summary><b>Me salió "Otra persona modificó este registro mientras lo editabas".</b></summary>
<br>
Alguien guardó un cambio en ese mismo registro después de que abriste el formulario. Cierra, actualiza el listado y vuelve a hacer tu cambio: así no se pierde el de la otra persona.
</details>

<details>
<summary><b>Los cambios no aparecen en la página publicada.</b></summary>
<br>
Recarga con <b>Ctrl + F5</b>. Si sigue igual, en Render entra al servicio <b>lotesmart → Manual Deploy → Deploy latest commit</b>.
</details>

---

<p align="center">
  Hecho por <a href="https://github.com/MARCOXD18414">@MARCOXD18414</a> · LoteSmart 2.0 · 2026
</p>
