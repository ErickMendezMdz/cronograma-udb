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
