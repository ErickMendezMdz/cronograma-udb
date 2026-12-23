# Prueba mínima de acceso restringido de Dot

Esta prueba es independiente del módulo manual de Recordatorios. Solo crea obligaciones y propuestas ficticias en un entorno nuevo, sin registrar dinero. No ejecutar sus SQL en el proyecto productivo ni habilitar allí el hook. No requiere desarrollar la API de Vercel.

## Diseño

Dot inicia sesión con correo y contraseña a través del mismo Supabase Auth (`signInWithPassword`) que utiliza `/login`. El hook de acceso asigna el rol PostgreSQL `dot_probe` únicamente a la identidad ficticia vinculada, inclusive cuando está deshabilitada. El rol puede ejecutar dos RPC de prueba, carece de pertenencia a `authenticated` y `service_role` y carece de permisos sobre las tablas financieras. El propietario ficticio conserva `authenticated`. Las RPC comprobadas derivan la identidad desde `auth.uid()` y el propietario de la vinculación privada; Dot no puede elegir otro propietario.

Los borradores usan una referencia ficticia única por propietario y una obligación ficticia. Repetir el contenido devuelve el mismo identificador; cambiar los datos de la misma referencia genera error. La aprobación cambia únicamente el estado del borrador ficticio. La implementación financiera posterior deberá utilizar las operaciones transaccionales existentes y la referencia real del depósito.

## 1. Ensayo real local (ya verificado)

Se ejecutó con Auth v2.180.0, PostgREST v12.2.12 y PostgreSQL 14.25 en loopback, sobre una base descartable. El ensayo instala también las migraciones financieras actuales **solo en la base local ficticia** para demostrar que el rol queda sin permiso de ejecutar esas RPC o consultar sus tablas. Las sesiones se guardan en un archivo privado temporal y se recuperan en otro proceso; se renueva el token sin contraseña y se elimina todo el entorno al completar. Se prueban reintentos de borradores, conflicto de referencia, rechazo de Dot y otro usuario al aprobar, aprobación del propietario, revocación incluso ante refresh y cero movimientos financieros.

```bash
bash supabase/tests/dot-access/test-local.sh
```

Requiere los binarios locales de PostgreSQL, GoTrue y PostgREST, Node y curl. Configurar `PG_BIN`, `PG_SHARE_DIR`, `PG_LOCAL_LIBRARY_PATH`, `AUTH_BIN`, `AUTH_MIGRATIONS`, `POSTGREST_BIN` con las rutas locales. El script no utiliza `.env` del portal.

## 2. Prueba remota en navegador (pendiente)

La página estática en `web/` emplea el SDK de Supabase instalado en el portal y `signInWithPassword`. Solo permite iniciar sesión con `dot-probe@example.com`, consultar la cuota ficticia y enviar un borrador. Conserva la sesión con el almacenamiento del navegador y permite renovarla. No tiene acción de aprobación. La autoridad sobre los permisos sigue en las RPC y el rol restringido. Se aloja en un proyecto Vercel separado, usando Vercel Drop, sin conectar este repositorio ni desplegar el portal.

### Preparar el Supabase de pruebas (una sola vez)

Si ya existe el proyecto aislado con el hook y las cuentas configurados, pasar directamente a la preparación de la página. De lo contrario:

1. Crear o elegir un proyecto Supabase nuevo, sin datos reales, con cupo disponible. Verificar que sea distinto al del portal. Ejecutar `01-probe.sql` en SQL Editor del proyecto aislado (exige el esquema público vacío).
2. En Authentication → Users, crear y confirmar manualmente tres cuentas ficticias: `dot-probe@example.com`, `erick-probe@example.com`, `other-probe@example.com`. Contraseñas distintas y aleatorias; no compartirlas por chat. No entregar todavía las credenciales de Dot.
3. Ejecutar `02-bind-fictitious-users.sql` y habilitar Authentication → Hooks → Custom Access Token Hook → PostgreSQL → `public.dot_probe_access_token_hook`. Si falla el rol restringido, detenerse antes de dar acceso a Dot.

### Habilitar la página HTTPS

Desde la raíz del repo, ejecutar:

```bash
node supabase/tests/dot-access/web/prepare.mjs
```

Introducir únicamente la URL HTTPS y clave pública/publishable (o legacy `anon`) del proyecto **ficticio** cuando se soliciten. El script genera una carpeta en `/tmp`, con la página, el SDK que ya está instalado y la configuración pública. No copia `.env`, no solicita la contraseña de Dot y no realiza conexiones. La dirección y clave pública quedan visibles en el cliente por diseño; claves secretas y `service_role` se rechazan.

Subir exclusivamente esa carpeta a [Vercel Drop](https://vercel.com/drop), creando un proyecto nuevo llamado, por ejemplo, `dot-acceso-prueba`. No seleccionar `cronograma-udb`, no conectar su repositorio y mantener el dominio de prueba independiente. Conservar el nuevo URL HTTPS para Dot. Vercel Drop permite subir sitios estáticos desde el navegador sin Git ni CLI. Si se usa un despliegue temporal sin sesión Vercel, revisar su expiración y reclamarlo solo si se necesita mantenerlo. Si la subida ofrece nombre de un proyecto existente, cancelar y crear uno separado.

### Validación con Dot desde el navegador

1. Abrir el URL de prueba. Erick introduce la contraseña ficticia de Dot directamente en el formulario (o por un mecanismo privado de intervención del navegador de Dot). No entregar contraseñas o tokens en el chat. Usar un perfil de navegador de prueba que Dot pueda conservar para la sesión posterior. Si no tiene intervención privada para el primer login, mantener pendiente la prueba externa.
2. Debe aparecer `Sesión iniciada` y `Acceso restringido`. Presionar **Consultar cuota**. Debe aparecer `Cuota ficticia A`, pendiente `$50.00`.
3. Con referencia `FICTICIO-001`, importe `$25.00`, presionar **Preparar borrador**. Debe aparecer `Borrador pendiente de aprobación` y un ID. Repetir la misma referencia e importe devuelve el mismo ID. La página carece de botón de aprobación.
4. Cerrar la pestaña sin usar **Cerrar sesión**. Abrir el mismo URL en otro momento, en el mismo perfil de navegador. Debe aparecer `Sesión recuperada` sin introducir contraseña. Presionar **Renovar sesión** y comprobar `Sesión renovada sin contraseña`; consultar la cuota y reenviar el borrador. El ID debe coincidir. Si Dot abre un perfil distinto, debe volver a iniciar sesión privadamente; no se trasladan tokens por chat.
5. Compartir una captura sin tokens, contraseñas ni otros datos; basta el texto de sesión, cuota ficticia y estado/ID del borrador. Erick puede comprobar el borrador ficticio con el revisor de abajo si se requiere. Las pruebas de aprobación y rechazo por API ya se realizaron de forma local.

La comprobación local de esta interfaz se ejecuta con `node supabase/tests/dot-access/web/test-page.mjs` y emula respuestas de la API solo para comprobar los controles nuevos. La prueba HTTPS real con Dot debe realizarse sobre su URL separado.

### Prueba HTTP anterior (referencia, no necesaria para la prueba de navegador)

### Instrucciones para Dot (sin valores secretos)

- Iniciar sesión con `POST <TEST_URL>/auth/v1/token?grant_type=password`, usando encabezado `apikey` de la clave pública y JSON con `email` y `password` desde su almacenamiento privado. Validar que el JWT contiene `role=dot_probe`.
- Guardar los tokens de sesión en almacenamiento privado persistente, cerrar/reiniciar el proceso y renovar mediante `POST <TEST_URL>/auth/v1/token?grant_type=refresh_token` con `{"refresh_token": "<token guardado>"}`. Sustituir la pareja de tokens por la nueva. No iniciar sesión de nuevo durante esta prueba; no imprimir tokens, contraseñas ni JWT.
- Para las RPC siguientes, usar `POST <TEST_URL>/rest/v1/rpc/<nombre>` con `apikey`, `Authorization: Bearer <access_token>` y `Content-Type: application/json`.

| RPC | JSON de entrada | Resultado esperado |
|---|---|---|
| `dot_probe_obligations` | `{}` | Una cuota ficticia, `pending_cents=5000` |
| `dot_probe_submit` | `{"p_reference":"FICTICIO-001","p_obligation_id":"<ID de la cuota devuelta>","p_amount_cents":2500}` | `status=pending` y `proposal_id` |
| `dot_probe_submit` (repetir idéntico) | Mismo JSON | Mismo `proposal_id`, sin duplicado |
| `dot_probe_submit` (misma referencia, otro importe) | Cambiar a `2600` | HTTP 400 / `22023` |
| `dot_probe_owner_approve` | `{"p_proposal_id":"<ID devuelto>"}` | HTTP 403 / `42501` |
| `dot_probe_owner_list` | `{}` | HTTP 403 / `42501` |

El resultado que Dot debe compartir es el rol, el hecho de que recuperó la sesión después del reinicio sin contraseña, los estados HTTP y el identificador ficticio de la propuesta. No debe compartir tokens o contraseñas.

### Revisar como Erick ficticio

El archivo `review-hosted.mjs` utiliza `signInWithPassword` de la misma biblioteca que el portal y solamente las RPC ficticias de lista y aprobación. Desde la raíz del repo, en una terminal privada:

```bash
read -p 'URL del proyecto ficticio: ' DOT_PROBE_TEST_URL
read -s -p 'Clave pública del proyecto ficticio: ' DOT_PROBE_PUBLIC_KEY; echo
read -s -p 'Contraseña de erick-probe@example.com: ' DOT_PROBE_OWNER_PASSWORD; echo
export DOT_PROBE_TEST_URL DOT_PROBE_PUBLIC_KEY DOT_PROBE_OWNER_PASSWORD
node supabase/tests/dot-access/review-hosted.mjs
unset DOT_PROBE_TEST_URL DOT_PROBE_PUBLIC_KEY DOT_PROBE_OWNER_PASSWORD
```

Debe aparecer un borrador ficticio de 2500 centavos. Seleccionar su ID para aprobar y verificar `status=approved`. Esto no registra un aporte real. Dot puede repetir el envío idéntico y debe recuperar el mismo ID con estado `approved`, sin generar otro borrador. Para cerrar la prueba se puede deshabilitar el vínculo en el proyecto aislado con `update dot_probe_private.identities set active=false;` y verificar que el acceso se rechaza aun con un token anterior o renovado. Desactivar no debe eliminar el vínculo, porque ello haría que futuros tokens volvieran al rol normal. Eliminar el proyecto aislado cuando ya no se necesite, mediante decisión explícita de Erick.

Antes de plantear el hook en producción, comprobar que no exista un hook activo incompatible, que el proyecto alojado acepta el rol de Data API personalizado, auditar privilegios concedidos a PUBLIC en todos los módulos y diseñar una transición que no emita tokens `authenticated` a Dot. La prueba local no demuestra todavía la conectividad desde el agente Dot externo ni cambia el portal publicado.
