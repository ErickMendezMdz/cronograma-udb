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
