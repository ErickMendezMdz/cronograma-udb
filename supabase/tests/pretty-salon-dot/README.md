# Pretty Salon — acceso restringido de Dot

## Diseño

La integración usa la cuenta Supabase Auth y el rol PostgreSQL
`reminder_dot` ya configurados. El permiso independiente vive en
`reminder_dot_private.salon_permissions`. El vínculo existente debe apuntar
a un usuario registrado como propietario en el catálogo de miembros del salón.
Los movimientos nuevos se guardan con el propietario vinculado y la auditoría
privada conserva el UUID de Dot, clave de operación, resumen y resultado.

Las consultas de Dot abarcan los movimientos de los usuarios actualmente
registrados en el equipo del salón, excluyendo las identidades Dot. Los
movimientos de cuentas ajenas al equipo quedan fuera. El modelo manual
histórico permite a miembros consultar todas las filas del módulo; antes
de activar, revisar si existen registros de antiguos miembros o cuentas no
asociadas al salón para conciliar esta diferencia sin reasignar datos.

El abono a gastos usa el saldo agregado vigente y el mismo orden de asignación
por fecha e ID que aplica el portal al consultar. La donación reduce la deuda
sin retirar dinero de caja. Los préstamos conservan responsable y medio.
El cobro de ingreso pendiente cambia exclusivamente estado, medio y nota,
manteniendo fecha original e importe, como el formulario existente. Por
eso se rechaza cuando la fecha original afecta un cuadre cerrado, aun
cuando el cobro sea actual. El servidor usa la fecha actual de El Salvador
para el cobro. Se rechazan fechas que afecten una quincena cerrada o un cuadre
en curso o reabierto. Las operaciones de Dot se serializan con escrituras
manuales mediante bloqueos breves de las tablas existentes. El abono se
valida antes de insertar; el flujo manual conserva su prevalidación actual
en el cliente y su proceso de cierre de varias solicitudes.

El UUID de operación identifica una confirmación. La misma clave y resumen
devuelven el resultado original; una nueva instrucción, aunque idéntica,
obtiene otra clave. Un cambio en el saldo consultado devuelve una propuesta
actualizada o un rechazo. El resultado de la operación se guarda con el
movimiento en la misma transacción. El historial audita la ejecución,
aunque posteriormente un usuario del flujo manual autorizado modifique o
elimine un registro. No se guardan credenciales.

## Instrucciones para Dot en su chat

1. Procesá una sola instrucción de Erick a la vez. Identificá uno de los
   tipos indicados abajo y pedí únicamente datos faltantes. No deduzcás
   fecha, medio, estado, categoría, importe ni responsable sin evidencia
   explícita del usuario. En campos opcionales (contacto y notas), confirmá
   que pueden quedar vacíos cuando no se desprenda de la instrucción.
   No uses valores por defecto del formulario manual para completar datos.
2. Entrá por el navegador a la sesión privada del portal y abrí Pretty Salon
   desde el enlace de la pantalla de Dot, o mediante `/pretty-escritorio`.
   Para un cobro, buscá el ingreso pendiente por concepto, cliente o ID.
   Si hay más de una coincidencia, pedí a Erick que identifique la correcta.
   Para un abono a gastos pendientes consultá el saldo vigente. No busqués
   registros ajenos al salón.
3. Mostrá en el chat todos los datos del objeto JSON. Para un cobro incluí
   los datos del ingreso consultado y para un abono los pendientes vigentes.
   Para revisar primero con el servidor, usá **Campos individuales → Revisar
   movimiento** y mostrá el resumen devuelto. Indicá las tres acciones
   **Confirmar movimiento**, **Corregir** y **Cancelar**, utilizando botones
   cuando el chat de Dot los admita, o solicitando esa respuesta textual
   explícita. En captura compacta el botón **Validar, registrar y verificar
   movimiento confirmado** se usa después de la aprobación de Erick.
4. Esperá la respuesta de Erick. Si elige Corregir, usá **Corregir** en el
   portal, modificá los campos indicados y presentá el nuevo resumen.
   Si elige Cancelar, usá **Cancelar** y terminá la instrucción. Esas
   acciones no crean movimientos financieros.
5. Únicamente si Erick confirma el resumen vigente, ejecutá el botón de captura compacta o, si revisaste desde los campos individuales, **Registrar movimiento confirmado en el chat**. Si los datos cambian, presentá el
   nuevo resumen y esperá otra confirmación. Si se pierde la respuesta,
   usá **Recuperar operación pendiente** y **Verificar registro**, conservando
   la misma clave y datos; no prepares una segunda operación para resolver
   el mismo intento. Mostrá el resultado verificado e ID del movimiento.
   Una instrucción nueva comienza con otro UUID, incluso si es igual a
   una venta anterior.

El portal no recibe eventos de confirmación de ChatGPT. La comprobación de
la aprobación en el chat es responsabilidad del agente Dot; Supabase
verifica la sesión, el permiso específico, los datos, el periodo, el saldo
y la idempotencia. El botón del portal ejecuta la operación autorizada
por la cuenta vinculada; no certifica una aprobación externa.

| Tipo | Campos que debe confirmar Erick |
|---|---|
| Ingreso | Fecha, concepto, categoría de ingresos, monto, medio, estado, cliente/contacto y notas opcionales |
| Gasto | Fecha, concepto, categoría de gastos, monto, medio, estado, proveedor/contacto y notas opcionales |
| Traslado | Fecha, monto, medio de origen, medio de destino, notas opcionales |
| Abono a gastos | Fecha, monto, medio (efectivo, banco o donación), notas opcionales |
| Retiro o reposición | Tipo, fecha, monto, responsable, medio, notas opcionales |
| Cobro de ingreso | Fecha efectiva actual, ingreso pendiente inequívoco, monto original y medio efectivo/banco |

La confirmación individual continúa en el chat de Dot. El portal ejecuta la operación confirmada y verifica su estado actual.

## Entrada compacta

La captura compacta utiliza el contrato de la RPC existente. Un ingreso de
prueba, por ejemplo:

```json
{"kind":"income","date":"2026-12-23","amount":25,"concept":"Prueba ficticia","category":"Servicios","method":"Efectivo","status":"paid","contact":"","notes":""}
```

Ingresar un único objeto JSON. El monto es un número. Los campos opcionales
deben incluirse como texto vacío cuando corresponda. Para otros tipos, usar
los nombres de campos que muestra el panel **Campos admitidos por tipo**.
El botón compacto ejecuta la vista previa, registro y consulta del resultado
con la aprobación individual de Erick ya obtenida en el chat. La clave se
guarda antes del intento de escritura. Si se pierde la respuesta, volver a
pulsar el botón con el mismo objeto recupera la operación intentada y conserva
su clave; si se guardó un resumen pendiente de revisión, muestra ese resumen. Si el servidor devuelve un cambio,
el resumen requiere otra aprobación. Para cobros, incluí en el JSON
`confirmed_target` con id, date, concept, category, contact, amount y method
del ingreso consultado y confirmado. Si esos datos faltan o cambiaron,
se presenta el resumen vigente sin escribir nada. El modo de campos
individuales permite revisar y cancelar antes del registro.

## Verificación del estado actual

La migración incremental `supabase/pretty_salon_dot_estado.sql` conserva las
operaciones existentes. Los registros nuevos incluyen una instantánea de
los campos contables al momento de confirmar; para operaciones anteriores
se reconstruye la comparación desde la solicitud y la vista previa
conservadas. Para cobros históricos, la vista previa incluía los campos
del ingreso pero no el UUID de su propietario. Si pasó a otro miembro
del mismo equipo y mantiene exactamente los mismos datos, ese cambio
de propietario no puede verificarse retrospectivamente. Los nuevos cobros
sí conservan ese dato. Si el movimiento queda fuera del equipo, el estado
indica modificación sin devolver sus datos actuales.

`pretty_salon_dot_result` y los reintentos de `pretty_salon_dot_register`
devuelven los estados siguientes:

- `registered`: el movimiento existe y sus datos coinciden con la operación.
- `modified`: sus datos actuales difieren; `current_movement` muestra los
  campos vigentes cuando corresponde al equipo.
- `deleted`: falta el movimiento de la operación original. No se recrea.
- `null` en consulta: no existe una operación confirmada accesible con esa clave.

La consulta mantiene el historial original y no da acceso a movimientos
ajenos. Si el movimiento fue eliminado manualmente, volver a registrar
requiere otra instrucción, una nueva aprobación de Erick y una nueva clave.
La comparación refleja el estado actual de los campos contables; si se
restauran los mismos valores, el estado vuelve a coincidir.

Para probar la migración de operaciones antiguas y nuevas con cambios
manuales, ejecutar el mismo guion local con `--estado`. El modo normal
también aplica la migración y comprueba las reglas anteriores.

### Publicación posterior

Solo con autorización de Erick: pausar el uso de Dot en Pretty Salon durante
la actualización (las pestañas anteriores muestran mensajes del contrato
previo). Ejecutar únicamente `pretty_salon_dot_estado.sql` sobre la versión
ya instalada, publicar el frontend y recargar la sesión de Dot. No requiere
cambiar la cuenta, RLS ni el Auth Hook. Las operaciones antiguas permanecen
en el historial. Si se necesita suspender el salón, usar su permiso
independiente sin afectar Recordatorios.

### Medición aislada de la captura

Con los binarios del ensayo local, ejecutar:

```bash
bash supabase/tests/pretty-salon-dot/test-local.sh --compact
```

Compara diez vistas previas por cada modo con el mismo RPC y los mismos
datos ficticios, tras una llamada de calentamiento. Mide el tiempo local
de preparación del objeto y respuesta de red, y luego registro y verificación.
Prueba además los siete contratos de entrada, rechazo de entradas inválidas,
corrección, cancelación y reintento con la misma clave. El guion comprueba
que existe exactamente un movimiento de $25 y ningún movimiento cancelado.

La medición no incluye el tiempo que Dot tarda en navegar, escribir, ni
esperar la respuesta de Erick en el chat; ese tiempo depende del agente
y la conexión. La captura de un ingreso con siete campos obligatorios
requiere siete cargas y una revisión mediante campos individuales,
frente a una carga y una revisión en el modo compacto.

## Prueba aislada

Reutiliza los binarios locales del ensayo de Recordatorios y crea una base
descartable con Auth y PostgREST en loopback; no crea otro proyecto alojado.
Ejecutar `bash supabase/tests/pretty-salon-dot/test-local.sh` con las variables
de binarios descritas en [la guía anterior](../dot-access/README.md).
El guion instala las migraciones existentes, configura el hook existente,
crea datos ficticios y ejecuta las operaciones controladas. Comprueba
acceso negativo, precisión, fechas cerradas, reintentos, dos ventas iguales,
concurrencia de abonos y saldos usando `buildCashBalances` y
`allocateExpensePayments` reales del portal.

## Activación posterior (solo con autorización de Erick)

1. Confirmar el proyecto, la cuenta existente y la versión de Recordatorios.
   Revisar en el panel que el propietario vinculado sea el propietario del
   salón. Confirmar si hay movimientos históricos no asociados al equipo
   mediante esta consulta de solo lectura, que devuelve únicamente un conteo:

```sql
with movement_owners as (
  select owner_id from public.pretty_salon_transactions
  union all select owner_id from public.pretty_salon_cash_transfers
  union all select owner_id from public.pretty_salon_expense_payments
  union all select owner_id from public.pretty_salon_loan_movements
)
select count(*) as movimientos_fuera_del_equipo
from movement_owners x
where not exists (
  select 1 from auth.users u
  join public.pretty_salon_team_members m on lower(m.email)=lower(u.email)
  where u.id=x.owner_id
);
```

Si hay movimientos fuera del equipo, revisar su pertenencia antes de
habilitar Dot. El sistema manual permite transferencias y reposiciones
por importes que pueden dejar un saldo negativo. La integración conserva
esas reglas; el único límite acumulado adicional validado para operaciones
existentes es el abono a gastos pendientes, que ya controlaba el formulario.
2. Para una instalación nueva, ejecutar `supabase/pretty_salon_dot.sql` y luego `supabase/pretty_salon_dot_estado.sql` después de los SQL
   ya instalados de Pretty Salon, Cuadre y Recordatorios Dot. La migración
   no crea cuentas ni concede el permiso a ninguna identidad.
3. En el SQL Editor, vincular el permiso a la identidad Dot existente
   con `active=false`. Reemplazar el marcador por su UUID verificado:

```sql
insert into reminder_dot_private.salon_permissions(dot_id,active)
values ('UUID_EXISTENTE_DOT'::uuid,false);
```

4. Publicar el frontend revisado por el flujo habitual de GitHub/Vercel,
   verificar que las cuentas manuales conservan el acceso y habilitar
   el permiso independiente:

```sql
update reminder_dot_private.salon_permissions set active=true
where dot_id='UUID_EXISTENTE_DOT'::uuid;
```

5. Verificar primero acceso y consultas. Los movimientos reales esperan la
   confirmación individual de Erick. Para suspender Pretty Salon, cambiar
   ese mismo permiso a `false`. Recordatorios, historial y cuenta de Dot
   se conservan; no desactivar el Auth Hook ni eliminar el vínculo.
