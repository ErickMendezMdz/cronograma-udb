# Integración Dot en desarrollo

La cuenta independiente de Dot inicia sesión en el portal con Supabase Auth.
El hook asigna el rol PostgreSQL restringido `reminder_dot` a la identidad
vinculada, incluidas las renovaciones de sesión. El formulario de Dot está
en `/prestamos`; Erick entra a Compras con tarjeta de crédito y abre
**Propuestas de Dot**.

## Contrato y operación

- Dot consulta obligaciones mediante `reminder_dot_snapshot()` y envía un
  borrador con `reminder_dot_submit`. La referencia bancaria es obligatoria;
  se normaliza y es única por propietario y cuenta. El mismo cuerpo y
  referencia devuelven el mismo identificador aun después de resolverlo.
  Cambios en ese cuerpo devuelven conflicto. El ID Gmail es opcional.
- Erick consulta páginas de 20, cambia los datos del reparto, revisa la
  vista previa, confirma bajo el bloqueo financiero compartido o rechaza
  con motivo. La propuesta conserva su solicitud original y su revisión.
  La cuenta y referencia forman la identidad del depósito y son fijas.
- Una coincidencia con un ingreso manual por cuenta, fecha e importe
  requiere revisar el candidato y confirmarlo como depósito distinto o
  vincularlo al movimiento existente. El historial manual carece de
  referencias bancarias; coincidencias con otra fecha o importe requieren
  revisión humana de la notificación y del banco.
- El servidor recalcula la cobertura, las recuperaciones y el remanente
  antes de llamar la confirmación existente. Una revisión desactualizada
  exige nueva confirmación. La recepción y el cierre del borrador se
  guardan en la misma transacción. Los casos o responsables que necesitan
  conciliación mantienen sus restricciones financieras.
- Si un aporte legado vinculado se corrige o elimina por el flujo manual,
  la referencia de Dot permanece registrada; revisar esa vinculación antes
  de considerar otro registro. Una propuesta vinculada o rechazada
  permanece en el historial y no se vuelve a consumir automáticamente.

## Prueba aislada

Ejecutar `bash supabase/tests/recordatorios-dot/test-local.sh`, con las
variables de binarios descritas en [la prueba de acceso](../dot-access/README.md).
El script crea PostgreSQL descartable, GoTrue y PostgREST en loopback, instala
el esquema manual y la integración, crea tres usuarios ficticios y prueba
login, renovación independiente, RPC, aislamiento, saldos, idempotencia y
concurrencia. No carga las variables de entorno del portal.

## Publicación en producción (requiere autorización)

Prueba funcional HTTPS completada por Dot y Erick en el proyecto aislado:
recepción ficticia de $60, $25 aplicados a Compra A y $35 a Compra B.
Los pendientes consultados por Dot después de aprobar fueron $25 y $45.
La persistencia de sesión entre ejecuciones independientes también fue
confirmada. Las pruebas de Auth, PostgREST y finanzas locales ya pasaron.
El ensayo funcional confirmó la aprobación y los saldos; no se recibió
una comprobación específica del abono a tarjeta en ese ensayo.

### 1. Instalar el esquema

- En el panel de Supabase, confirmar que se seleccionó el proyecto del portal,
  que la versión manual está activa y que no hay otro Custom Access Token
  Hook habilitado. Si existe otro hook, detenerse para revisar su composición.
- En SQL Editor ejecutar **completo y en una sola ejecución**
  [recordatorios_dot.sql](../../recordatorios_dot.sql). Este es el único
  archivo de migración de producción. Requiere las RPC manuales, las lecturas
  y la transición ya instaladas. No ejecutar las semillas ni los SQL
  de pruebas ni repetir la reconstrucción histórica.
- La instalación es transaccional y aborta si el rol hereda permisos
  incompatibles, tiene acceso directo a relaciones públicas o puede ejecutar
  RPC financieras u otras funciones privilegiadas inesperadas. Si falla,
  compartir el texto del error y detener la activación. No cambiar los
  permisos de otros módulos para forzar la instalación.
- Confirmar la instalación con las siguientes consultas de solo lectura.
  Las dos funciones de Dot deben aparecer y `identidades` y `propuestas`
  deben valer cero en una instalación nueva.

```sql
select proname
from pg_proc
where pronamespace = 'public'::regnamespace
  and proname like 'reminder\_%' escape '\'
  and has_function_privilege('reminder_dot', oid, 'EXECUTE')
order by proname;

select (select count(*) from reminder_dot_private.identities) as identidades,
       (select count(*) from reminder_dot_private.proposals) as propuestas;
```

El SQL conserva las tablas y movimientos del flujo manual. Extrae el
normalizador de recepciones y la lectura financiera a funciones compartidas,
manteniendo las interfaces públicas vigentes. El hook devuelve el evento
sin cambios para usuarios sin una identidad Dot vinculada. La instalación
en la base real y los permisos de otros módulos se verifican al ejecutar
la migración; no se ha inspeccionado producción durante la preparación.

### 2. Configurar Auth y crear la cuenta

1. En Authentication → Hooks, agregar el **Custom Access Token Hook** de
   tipo PostgreSQL, esquema `public`, función
   `reminder_dot_access_token_hook`. Guardar y habilitar. No modificar los
   otros hooks ni la configuración habitual de registro o inicio de sesión.
   Comprobar que Erick y los usuarios existentes pueden iniciar sesión y
   mantienen su portal habitual.
2. En Authentication → Users, crear una cuenta nueva y exclusiva para Dot
   con correo y contraseña propios, confirmada desde el panel. No iniciar
   sesión con esa cuenta ni entregar las credenciales todavía. Obtener los
   UUID de la nueva cuenta y de la cuenta existente de Erick desde esa lista.
3. Ejecutar este SQL reemplazando ambos marcadores por los UUID del panel.
   El vínculo nace deshabilitado para que la cuenta permanezca restringida
   durante la ventana de publicación.

```sql
insert into reminder_dot_private.identities (dot_id, owner_id, active)
values ('UUID_DE_DOT'::uuid, 'UUID_DE_ERICK'::uuid, false);
```

Comprobar que la cuenta vinculada recibe el rol restringido incluso estando
deshabilitada, mediante una comprobación del hook desde SQL Editor que
no emite tokens ni cambia registros.

```sql
select
  public.reminder_dot_access_token_hook(
    jsonb_build_object('user_id', dot_id,
      'claims', jsonb_build_object('role', 'authenticated'))
  ) #>> '{claims,role}' as rol_dot,
  public.reminder_dot_access_token_hook(
    jsonb_build_object('user_id', owner_id,
      'claims', jsonb_build_object('role', 'authenticated'))
  ) #>> '{claims,role}' as rol_erick,
  active
from reminder_dot_private.identities
where dot_id = 'UUID_DE_DOT'::uuid;
```

Resultado esperado: `reminder_dot`, `authenticated`, `false`.
Referencia oficial: [Custom Access Token Hook](https://supabase.com/docs/guides/auth/auth-hooks/custom-access-token-hook).

### 3. Publicar y habilitar

- Tras confirmación del SQL y autorización expresa, integrar la rama
  `feature/recordatorios-dot` en `main` mediante fast-forward si sigue
  siendo posible, y hacer push de `main` a GitHub. Esperar que Vercel
  confirme el despliegue de ese commit. Si `main` avanzó, revisar antes.
- Erick abre el portal habitual y verifica saldos, acceso a recepciones,
  historial, vista por persona y **Propuestas de Dot** (lista vacía).
- Solo después de verificar el frontend, habilitar el vínculo:

```sql
update reminder_dot_private.identities set active = true
where dot_id = 'UUID_DE_DOT'::uuid and owner_id = 'UUID_DE_ERICK'::uuid;
```

- Introducir las credenciales de Dot mediante el formulario privado del
  navegador, sin enviarlas por chat. Dot debe llegar a la pantalla de
  obligaciones y borradores. Comprobar una consulta de obligaciones sin
  registrar dinero. Las aprobaciones financieras reales requieren
  autorización individual de Erick; evitar simular depósitos en producción.

### 4. Suspensión y recuperación

Si falla la integración, deshabilitar el vínculo:

```sql
update reminder_dot_private.identities set active = false
where dot_id = 'UUID_DE_DOT'::uuid;
```

Dot queda bloqueado tanto con el token actual como con renovaciones futuras.
Conservar la fila y el hook; quitar el hook mientras la cuenta pueda iniciar
sesión emitiría el rol normal. Si falla el frontend, recuperar el despliegue
anterior en Vercel manteniendo el vínculo deshabilitado. Las recepciones
confirmadas y los borradores permanecen en la base y el flujo manual puede
seguir operando con las RPC existentes. Si el fallo afecta el inicio de
sesión de los usuarios, suspender el vínculo, bloquear la cuenta Dot desde
Auth antes de desactivar el hook y restaurar la configuración de Auth previa.
Si hay movimientos ya confirmados, revisarlos en el historial y usar las
operaciones financieras vigentes para cualquier corrección autorizada.
No borrar tablas, vínculos ni datos para revertir la publicación.

Gmail se consulta directamente desde Dot. La integración utiliza las tablas,
RPC, Auth y hosting actuales, sin servicio adicional.

## Propuestas combinadas con Spotify Familiar

La migración incremental `supabase/recordatorios_dot_spotify.sql` depende de
`spotify_family.sql` y de la integración Dot de Recordatorios instalada.
El mismo rol restringido consulta únicamente las mensualidades pendientes de
Spotify del propietario vinculado. Erick revisa todas las aplicaciones en
**Recordatorios → Compras con tarjeta de crédito → Propuestas de Dot**.
Spotify Familiar ofrece un enlace a esa pantalla; Dot puede entrar desde
cualquiera de los dos módulos.

Un único borrador conserva referencia bancaria, cuenta, depositante, fecha,
monto íntegro y los destinos. Por ejemplo, un depósito de $25 distribuido
en $20 a Recordatorios y $5 a Spotify crea una recepción financiera de $20
y aplicaciones de Spotify por $5 en la misma transacción. La propuesta
conserva el monto íntegro de $25 y los identificadores de ambos resultados.
Los $5 de Spotify quedan fuera del remanente de Recordatorios. Si todo el
depósito va a Spotify, se conserva la propuesta aprobada con sus aplicaciones
sin crear una recepción de importe cero. El importe no destinado a Spotify
se mantiene en la recepción de Recordatorios, incluido su posible remanente.

El módulo Spotify admite un pago parcial y aplica la cuota vigente a las
mensualidades históricas. Dot usa el importe explícito indicado por Erick y
completa la primera mensualidad pendiente antes de avanzar, saltando los
meses ya cubiertos y sin superar el saldo de cada cuota. La consulta
incluye únicamente mensualidades vencidas o del mes corriente de miembros
activos. Si el importe supera el saldo total actual o la primera mensualidad
solicitada ya cambió, el servidor devuelve una revisión bloqueada. Erick
debe corregir el destino antes de aprobar. Si cambia una cobertura entre
revisión y aprobación, el servidor exige una nueva confirmación.

Las aplicaciones de Spotify reutilizan los registros por miembro y mes de
Spotify. Al completar un pago parcial se conserva el importe acumulado y
las notas existentes, y se añade la referencia del depósito. La fecha y
medio corresponden a la última aportación, como en el flujo manual. La
propuesta guarda el importe previo, aplicado y final por cuota, junto con
su identificador. Las correcciones y eliminaciones manuales de Spotify
conservan las reglas existentes; la referencia aprobada no vuelve a
consumirse. El bloqueo de las tablas Spotify durante la aprobación protege
la validación y escritura de la operación. El formulario manual mantiene su
mecanismo actual de upsert con los saldos cargados en el navegador, por lo
que una pestaña manual desactualizada debe recargarse antes de guardar un
pago después de una aprobación de Dot. No se revocaron sus permisos.

La identidad de depósito sigue siendo única por propietario, cuenta y
referencia. Las coincidencias con recepciones anteriores, sus porciones y
pagos Spotify en la misma fecha requieren revisión; una coincidencia
manual no prueba por sí sola que sea el mismo depósito. Para depósitos
mixtos, la opción de vincular un movimiento manual individual queda
bloqueada porque una sola fila no representa las dos aplicaciones.
El propietario puede rechazar el borrador o confirmar explícitamente que es
otro depósito. Las versiones anteriores del revisor no pueden modificar,
aprobar o vincular propuestas con destinos Spotify.

### Entrada compacta de Dot

Consultá obligaciones para identificar los UUID de compras, participantes,
cuentas y miembros de Spotify. La sección **Identificadores para entrada
compacta** muestra los datos necesarios. Prepará el depósito íntegro en un
único objeto, por ejemplo:

```json
{
  "reference": "REFERENCIA_BANCARIA_REAL",
  "email_message_id": "ID_GMAIL",
  "p_account_id": "UUID_CUENTA",
  "p_payer_name": "Depositante",
  "p_amount": 25,
  "p_received_at": "2026-12-23",
  "p_notes": "",
  "p_targets": [
    {"case_id":"UUID_CASO","purchase_id":"UUID_COMPRA","participant_id":"UUID_PARTICIPANTE","amount":20}
  ],
  "p_spotify_targets": [
    {"member_id":"UUID_MIEMBRO","billing_month":"2026-12","amount":5}
  ]
}
```

Usá arreglos vacíos cuando un módulo no reciba aplicaciones. Para Spotify,
`billing_month` identifica la primera mensualidad pendiente que se pretende
cubrir y `amount` el importe total destinado a ese miembro. El servidor
elige el reparto exacto por cuota. Enviá el objeto con **Enviar depósito
completo a Erick**. Dot solo puede crear el borrador. Erick puede corregir,
revisar la propuesta vigente, rechazar o aprobar todo junto.

### Pruebas y publicación

Reutilizar los binarios del ensayo local de Auth, PostgREST y PostgreSQL:
```bash
bash supabase/tests/recordatorios-dot/test-local.sh --spotify
```
El ensayo usa exclusivamente una base nueva descartable en loopback,
sin crear otro proyecto alojado. Incluye pago exclusivo Spotify, depósito
mixto, cuota ya pagada, pago parcial, rechazo, reintento, revisión de saldo
cambiado, corrección de borrador, permisos negativos y rollback de una
aprobación si falla el registro Spotify después de preparar Recordatorios.

Tras autorización de Erick, aplicar únicamente
`supabase/recordatorios_dot_spotify.sql` en el proyecto del portal con
Spotify y Recordatorios Dot ya instalados. No crear cuentas ni cambiar el
Auth Hook. Publicar el frontend actualizado mediante el flujo habitual.
La migración no concede escrituras directas sobre las tablas Spotify al
rol Dot; puede activarse con la cuenta restringida existente. Queda
pendiente el ensayo funcional conjunto en el navegador y chat de Dot
para medir la nueva captura, confirmar los datos que detecta en Gmail
y revisar ambos resultados en el portal.

## Compras solicitadas por Erick (bloque 5, en desarrollo)

Dot prepara una propuesta únicamente por instrucción expresa de Erick. Si
faltan datos, el caso o tarjeta son ambiguos, o aparece una posible compra
duplicada, debe consultar a Erick. No usar avisos bancarios de compras como
origen. La solicitud en el chat es una regla de actuación del agente.
Supabase no recibe una confirmación autenticada de ese chat. La aprobación
se hace una sola vez en la sesión de Erick en **Propuestas de Dot**.

1. En `/prestamos`, Dot pulsa **Consultar obligaciones** y consulta **Tarjetas
   y casos para compras solicitadas por Erick**. Elegir los UUID del catálogo.
2. Para cada solicitud nueva crear un UUID de operación y conservarlo incluso
   si se pierde la respuesta. Pegar una sola compra en **Entrada compacta**.
   Ejemplo ficticio de un caso nuevo sin tarjeta:

   ```json
   {"kind":"purchase","requestId":"00000000-0000-4000-8000-000000000101","purchase":{"caseType":"shared","title":"Caso ficticio","participantNames":["Ana"],"description":"Compra ficticia","amount":25,"purchaseDate":"2027-01-07","cardId":null}}
   ```

   Para reutilizar un caso sustituir `title` y `participantNames` por `caseId`.
   En compartidas el servidor reparte entre todos los responsables. Para
   tasa cero usar `caseType: "installment"`, tarjeta, `installmentCount`,
   `firstInstallmentDate` y `participantAmounts`. En casos nuevos enviar
   importes en el orden de los nombres. En casos existentes enviar un objeto
   de UUID de responsable a importe, incluyendo las partes de cero.
3. Mostrar en el chat el resumen del servidor, con identificación y revisión,
   caso, tarjeta, importe, fechas, reparto, saldos previstos y coincidencias.
   Para corregir antes de confirmar, reenviar el cuerpo completo con la misma
   clave y `revision` igual a la versión vigente. Repetir la misma solicitud
   sin cambios devuelve el estado actual. Una clave reutilizada con datos
   distintos sin revisión válida produce conflicto.
4. Erick consulta las propuestas en el panel habitual. Si hay coincidencias,
   comprobar que sean compras distintas antes de marcar la casilla. Pulsar
   **Confirmar movimiento** o **Rechazar propuesta**. Si cambia el calendario,
   el reparto, el saldo o las coincidencias, el servidor devuelve otra versión
   sin registrar la compra. Una referencia cerrada o inválida exige corregir
   el borrador. No se requieren aprobaciones adicionales en el chat.
5. Dot usa **Verificar estado** con el ID de propuesta. Informar éxito solo
   cuando aparezca **Compra vigente y verificada** y coincidan la revisión
   y el ID de compra. Si se perdió la respuesta, consultar la misma propuesta.
   El estado modificado o eliminado conserva la decisión original y jamás
   recrea la compra. Otra compra requiere solicitud y clave nuevas.

### Pruebas específicas

Con las variables PostgreSQL de la suite local (`PG_BIN` y, si corresponde,
`PG_SHARE_DIR` y `PG_LOCAL_LIBRARY_PATH`), ejecutar desde la raíz:

```bash
bash supabase/tests/validate_recordatorios_migration.sh --dot-compras
node features/recordatorios/tests/dot-purchases.test.mjs
```

El guion usa el socket privado del clúster descartable, roles emulados y
datos ficticios. Incluye permisos, cambios de versión, reintentos, fallo
intermedio y dos confirmaciones simultáneas. La prueba de interfaz usa
renderizado estático y RPC simuladas.

### Publicación de compras (requiere autorización)

1. Verificar que el proyecto vigente ya tenga la integración de Dot y la
   migración de oportunidades. Ejecutar únicamente
   [recordatorios_dot_compras.sql](../../recordatorios_dot_compras.sql)
   en SQL Editor. La instalación no habilita cuentas. Mantener el Auth Hook
   existente y la identidad vinculada.
2. Tras confirmar el SQL, integrar la rama en `main`, publicar por GitHub
   y comprobar el despliegue en Vercel. Verificar el panel de propuestas
   y las consultas de depósitos antes de habilitar compras.
3. Con los UUID de la identidad ya vinculada, activar únicamente el permiso
   de compras. Sustituir ambos marcadores en el editor privado.

   ```sql
   insert into reminder_dot_private.purchase_permissions (dot_id, active)
   select dot_id, true from reminder_dot_private.identities
   where dot_id='UUID_DE_DOT'::uuid and owner_id='UUID_DE_ERICK'::uuid and active
   on conflict (dot_id) do update set active=true
   returning dot_id, active;
   ```

   Debe aparecer una fila con `active = true`. Si no aparece, revisar el vínculo
   antes de continuar. Recargar las sesiones. Verificar el catálogo y la
   ausencia de aprobación en Dot. Probar la primera compra real únicamente
   cuando Erick la solicite, comprobar la revisión y el saldo tras aprobarla.
4. Para suspender compras, cambiar el permiso a `false`, conservando la
   identidad y el historial. Los borradores pendientes quedan bloqueados
   para aprobación. Si se requiere revertir el frontend, desactivar primero
   este permiso y conservar el esquema y las compras ya registradas.

   ```sql
   update reminder_dot_private.purchase_permissions set active=false
   where dot_id='UUID_DE_DOT'::uuid returning active;
   ```

## Pagos directos a TC

La migración [recordatorios_dot_directos.sql](../../recordatorios_dot_directos.sql)
requiere el flujo financiero manual y la identidad de Dot habilitada. Tras la
autorización de publicación, aplicar primero la migración y luego publicar
el portal. El permiso de compras es independiente.

Para el reparto entre compras, aplicar después de la migración inicial
[recordatorios_dot_directos_multiple.sql](../../recordatorios_dot_directos_multiple.sql)
antes de publicar el portal actualizado. El formato anterior de una compra
sigue disponible. La nueva RPC admite entre 1 y 50 compras de la misma tarjeta.

En `/prestamos`, Dot consulta obligaciones y elige «Preparar pago directo a
TC». El botón completa los identificadores y sugiere el saldo de la cuota.
Dot debe verificar fecha y monto y completar la referencia del comprobante.
Para agregar otra compra de la misma tarjeta, elegir «Agregar compra al pago».
Verificar los importes en la entrada compacta y enviar una única propuesta.
Ejemplo con identificadores ficticios que deben sustituirse por los del portal.

```json
{
  "kind": "direct_card",
  "reference": "TC-133",
  "card_id": "UUID_DE_LA_TARJETA",
  "amount": 133.34,
  "paid_at": "2026-12-22",
  "targets": [
    {"case_id": "UUID_DEL_CASO", "purchase_id": "UUID_CARTERA", "participant_id": "UUID_ERICK", "amount": 120.21},
    {"case_id": "UUID_DEL_CASO", "purchase_id": "UUID_GALVANISSA", "participant_id": "UUID_ERICK", "amount": 13.13}
  ]
}
```

Cada compra aparece una sola vez. La suma debe coincidir con el total en
centavos. El orden de las compras no afecta los reintentos. Cambiar un importe
o destino con la misma referencia genera un conflicto. La aprobación registra
una operación con un aporte por caso y responsable. Un fallo en cualquier
cuota revierte toda la transferencia. El formato original para una compra
también se admite.

```json
{
  "kind": "direct_card",
  "reference": "FICTICIO-01",
  "case_id": "UUID_DEL_CASO",
  "purchase_id": "UUID_DE_LA_COMPRA",
  "participant_id": "UUID_DEL_RESPONSABLE",
  "card_id": "UUID_DE_LA_TARJETA",
  "amount": 120.21,
  "paid_at": "2026-12-20"
}
```

El servidor asigna el monto desde la primera cuota pendiente. La referencia
se normaliza por propietario y tarjeta. Repetir los mismos datos devuelve la
misma propuesta. En «Propuestas de Dot», Erick revisa fecha, referencia,
responsable, tarjeta, compra y cuotas. Si el reparto cambió, debe aprobar la
nueva revisión. Las coincidencias por fecha y monto requieren confirmar que
se trata de otro pago. Una referencia idéntica en un pago previo bloquea
la aprobación. El ID de la propuesta identifica la operación financiera.

Pruebas con los binarios locales de PostgreSQL y datos ficticios.

```bash
bash supabase/tests/validate_recordatorios_migration.sh --dot-directos
node --test features/recordatorios/tests/*.test.mjs
```

### Redondeo en pagos directos de tasa cero

La migración [recordatorios_redondeo.sql](../../recordatorios_redondeo.sql)
depende de la versión de varias compras. Su publicación requiere autorización.
En «Propuestas de Dot», Erick puede marcar una diferencia de redondeo en la
compra correspondiente. La revisión conserva el ID, la referencia, el total
y el reparto. La nueva versión muestra el importe anterior y el real de la
cuota y el ajuste inverso de la última pendiente. Erick debe aprobar esa
versión para registrar el pago. En el panel manual se marca la diferencia y
se confirma el ajuste mostrado.

La primera cuota pendiente debe estar sin coberturas previas y diferir por
exactamente un centavo. Si falta una cuota posterior pendiente, cambia el
saldo o la diferencia es mayor, se requiere revisión. Los pagos parciales
ordinarios mantienen su saldo. El ajuste autorizado queda en
`reminder_financial_operations.result.preview.request.rounding`. La lectura
financiera deriva los importes de las cuotas sin alterar las compras ni
crear abonos por el centavo.

La prueba `--dot-directos` incluye una propuesta ficticia anterior a la
migración por $133.34. De ese total, $120.21 cubren cartera y $13.13 cubren
Galvanissa. En el ejemplo de tres cuotas de $13.14, diciembre queda en
$13.13, enero en $13.14 y febrero en $13.15. También se comprueban el
redondeo inverso, los reintentos y el pago del saldo ajustado.

### Reabrir un pago directo rechazado

Aplicar [recordatorios_dot_reabrir_directos.sql](../../recordatorios_dot_reabrir_directos.sql)
después de la migración de redondeo y antes de publicar el portal. En
«Propuestas de Dot», Erick puede elegir «Reabrir propuesta» en un pago directo
rechazado. Reenviar la misma referencia desde Dot devuelve su estado actual.

La reapertura conserva el ID, la referencia, el monto y los destinos. Guarda
la revisión rechazada, el resumen anterior, las fechas y el responsable en
`reopen_history`. La nueva revisión queda pendiente con cuotas y coincidencias
recalculadas. Si corresponde, marcar el redondeo de nuevo y revisar la versión
resultante antes de aprobar. Solo la aprobación registra el movimiento.

Se bloquea la reapertura si ya existe una operación, un pago con la misma
referencia o un reparto inválido. Las coincidencias de fecha e importe
requieren confirmar que se trata de otro pago. La prueba `--dot-directos`
cubre el ciclo completo con la transferencia ficticia de $133.34.
