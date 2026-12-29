# Fase 1 — Diagnóstico y propuesta de diseño

**Etapa 1.1 · Recordatorios → Compras con tarjeta de crédito**

## Resumen ejecutivo

El modelo actual permite registrar aportes por participante dentro de un caso y distribuir posteriormente ese dinero hacia tarjetas o cuentas. En las compras a tasa cero, el avance de las cuotas se calcula automáticamente por orden de vencimiento.

Para implementar la mejora solicitada recomiendo incorporar una **operación principal de recepción de dinero**, vinculada a los aportes existentes, y permitir que estos identifiquen compras y cuotas específicas.

La solución requiere una ampliación pequeña del esquema de Supabase, una función RPC transaccional y ajustes en los cálculos de saldos. Es posible reutilizar los catálogos y buena parte del modelo financiero vigente.

El diagnóstico se realizó exclusivamente mediante lectura del repositorio.

---

## A. Estado actual del repositorio

| Elemento | Estado verificado |
|---|---|
| Rama | `main` |
| Último commit | `b3e058e` |
| Mensaje | `fix: iniciar arrastre de caja desde octubre de 2026` |
| Referencia remota local | `origin/main` |
| Árbol de trabajo | Limpio |
| Cambios locales detectados | Ninguno |

Se revisaron las instrucciones de [AGENTS.md](./AGENTS.md) y [context/contexto.md](./context/contexto.md), así como los archivos del dominio y sus referencias en el repositorio.

**Alcance de la verificación:** análisis estático del código y del esquema SQL versionado. El estado efectivo de la base de datos remota queda pendiente de comprobación en una etapa autorizada.

## B. Arquitectura y modelo de datos actual

### Arquitectura verificada

El módulo sigue la arquitectura modular del proyecto.

```mermaid
flowchart TD
    A["/prestamos"] --> B["RemindersDashboard"]
    B --> C["Cosas prestadas"]
    B --> D["SharedPurchasesDashboard"]
    D --> E["Compras compartidas"]
    D --> F["Compras a tasa cero"]
    D --> G["Por persona"]
    D --> H["useSharedPurchases"]
    H --> I["remindersService"]
    I --> J["Supabase"]
```

La página carga el dashboard de Recordatorios y este permite acceder a las dos vertientes. El hook administra la sesión, los datos y las operaciones, mientras que el servicio realiza las consultas a Supabase.

Referencias:

- [app/prestamos/page.tsx:4](app/prestamos/page.tsx:4)
- [RemindersDashboard.tsx:8](features/recordatorios/components/RemindersDashboard.tsx:8)
- [SharedPurchasesDashboard.tsx:15](features/recordatorios/components/SharedPurchasesDashboard.tsx:15)
- [useSharedPurchases.ts:42](features/recordatorios/hooks/useSharedPurchases.ts:42)

### Tablas existentes

| Tabla | Responsabilidad |
|---|---|
| `reminder_credit_cards` | Catálogo de tarjetas de crédito. |
| `reminder_savings_accounts` | Catálogo de cuentas receptoras. |
| `reminder_shared_cases` | Casos compartidos y a tasa cero. |
| `reminder_case_participants` | Participantes de cada caso. |
| `reminder_shared_purchases` | Compras registradas. |
| `reminder_purchase_shares` | Responsabilidad económica de cada participante por compra. |
| `reminder_shared_payments` | Aportes realizados por participantes. |
| `reminder_fund_allocations` | Destinos posteriores de los fondos recibidos. |

### Relaciones actuales

```mermaid
erDiagram
    CASO ||--o{ PARTICIPANTE : contiene
    CASO ||--o{ COMPRA : contiene
    CASO ||--o{ APORTE : recibe
    COMPRA ||--o{ RESPONSABILIDAD : distribuye
    PARTICIPANTE ||--o{ RESPONSABILIDAD : asume
    PARTICIPANTE ||--o{ APORTE : realiza
    APORTE ||--o{ DESTINO_FONDOS : financia
    TARJETA o|--o{ COMPRA : corresponde
    TARJETA o|--o{ DESTINO_FONDOS : recibe
    CUENTA o|--o{ APORTE : recibe
```

Las cuotas individuales se generan dinámicamente utilizando el monto, la cantidad de cuotas, la fecha inicial y las responsabilidades registradas.

Actualmente carecen de una tabla propia y pueden identificarse conceptualmente mediante el ID de la compra y el número de cuota.

Referencias: [recordatorios_compras.sql:4](supabase/recordatorios_compras.sql:4), [types.ts:125](features/recordatorios/types.ts:125) y [utils.ts:84](features/recordatorios/utils.ts:84).

## C. Flujo actual de registro y aplicación de aportes

### C.1. Tarjetas y cuentas

Las tarjetas registran nombre, banco, día de corte y día límite de pago.

Las cuentas registran nombre, banco y tipo de cuenta. Funcionan como referencias para identificar el origen o destino del dinero recibido.

Ambos catálogos permiten creación, edición y eliminación. Al eliminar una tarjeta o cuenta, algunas referencias históricas pasan a `null` mediante las claves foráneas.

Referencias: [ReminderSetup.tsx:21](features/recordatorios/components/ReminderSetup.tsx:21) y [remindersService.ts:122](features/recordatorios/services/remindersService.ts:122).

### C.2. Casos y participantes

Cada participante pertenece a un caso específico y posee su propio identificador UUID.

Una misma persona puede aparecer en distintos casos con identificadores diferentes.

La vista «Por persona» agrupa nombres normalizados, considerando mayúsculas y espacios. Esta agrupación sirve para presentar saldos, pero carece de una identidad global que permita asegurar que dos nombres iguales representan a la misma persona.

Referencias: [recordatorios_compras.sql:25](supabase/recordatorios_compras.sql:25) y [personBalances.ts:52](features/recordatorios/personBalances.ts:52).

### C.3. Compras y responsabilidades

| Característica | Compra compartida | Compra a tasa cero |
|---|---|---|
| Participantes mínimos | 2 | 1 |
| Distribución | Equitativa | Personalizada |
| Compras por caso | Varias | Varias |
| Fechas de pago | Dos oportunidades | Calendario mensual |
| Tarjeta | Opcional | Requerida por el formulario |

En compras compartidas, cada responsabilidad se redondea hacia arriba al centavo.

En tasa cero, cada compra conserva su distribución total y su propio calendario. Las cuotas se calculan repartiendo los centavos entre los meses correspondientes.

El monto total de una cuota y las responsabilidades individuales se redondean independientemente. Esto puede producir pequeñas diferencias entre ambos valores.

Referencias: [SharedCaseForm.tsx:33](features/recordatorios/components/SharedCaseForm.tsx:33), [InstallmentCaseForm.tsx:23](features/recordatorios/components/InstallmentCaseForm.tsx:23) y [utils.ts:64](features/recordatorios/utils.ts:64).

### C.4. Registro de aportes

Cada aporte contiene obligatoriamente:

- Un caso.
- Un participante.
- Un monto.
- Una fecha.

También admite método, notas, ruta de pago y referencias opcionales a cuenta o tarjeta.

Existen diferencias entre los dos formularios actuales.

**Compra compartida**

El aporte se registra directamente para un participante del caso. Acepta excedentes después de mostrar una confirmación. El formulario carece de selector de cuenta receptora.

Referencia: [SharedCaseDetail.tsx:105](features/recordatorios/components/SharedCaseDetail.tsx:105).

**Compra a tasa cero**

Permite registrar un depósito recibido en una cuenta o un pago directo a tarjeta. Si el usuario registra un pago directo, el servicio crea también una fila de destino a tarjeta por el mismo importe.

Referencias: [InstallmentCaseDetail.tsx:154](features/recordatorios/components/InstallmentCaseDetail.tsx:154) y [remindersService.ts:245](features/recordatorios/services/remindersService.ts:245).

### C.5. Aplicación del dinero a una tarjeta

El dinero recibido puede destinarse posteriormente mediante `reminder_fund_allocations`.

Esta operación registra:

- El aporte que financia el movimiento.
- El monto utilizado.
- La fecha de aplicación.
- La tarjeta u otro destino.
- Las notas.

Los formularios calculan el importe disponible restando los destinos anteriores al monto del aporte.

Referencias: [SharedCaseDetail.tsx:116](features/recordatorios/components/SharedCaseDetail.tsx:116) y [InstallmentCaseDetail.tsx:161](features/recordatorios/components/InstallmentCaseDetail.tsx:161).

### C.6. Aplicación automática a cuotas

La asignación automática existe como cálculo derivado en el frontend.

El orden actual es el siguiente:

1. `getInstallments()` genera todas las cuotas del caso.
2. Las ordena por fecha de vencimiento.
3. Se suma el dinero recibido por cada participante.
4. El dinero cubre sucesivamente las cuotas más antiguas de ese participante.
5. El saldo sobrante pasa a la cuota siguiente.

Los pagos a tarjeta tienen un cálculo adicional que considera el participante y la tarjeta correspondiente.

| Función | Responsabilidad |
|---|---|
| `getInstallments()` | Generación y ordenamiento de cuotas. |
| `getParticipantBalances()` | Saldos y vencimientos por participante. |
| `installmentProgress` | Avance de recepción y pagos a tarjeta por cuota. |
| `currentPendingCents()` | Saldo actualmente exigible en la vista por persona. |

Referencias: [utils.ts:84](features/recordatorios/utils.ts:84), [utils.ts:107](features/recordatorios/utils.ts:107), [InstallmentCaseDetail.tsx:93](features/recordatorios/components/InstallmentCaseDetail.tsx:93) y [personBalances.ts:28](features/recordatorios/personBalances.ts:28).

Cuando varias cuotas coinciden en la misma fecha, el algoritmo carece de un criterio financiero explícito de desempate.

### C.7. Saldos, pagos parciales y excedentes

Los pagos parciales están soportados. Un participante puede realizar varios aportes y su saldo disminuye a medida que se acumulan.

El saldo individual se obtiene mediante:

`Pendiente = máximo(0, asignado − recibido)`

El dinero todavía sin destinar se calcula con:

`Disponible = máximo(0, recibido − destinos registrados)`

Si una persona aporta más de lo que debe, el exceso queda incluido dentro de sus pagos acumulados. Puede cubrir compras o cuotas posteriores del mismo caso.

Actualmente ese excedente carece de un registro independiente que permita reservarlo para distribuirlo entre otros casos.

Referencia: [utils.ts:107](features/recordatorios/utils.ts:107) y [utils.ts:164](features/recordatorios/utils.ts:164).

## D. Capacidades existentes y limitaciones comprobadas

| Capacidad | Estado |
|---|---|
| Registrar un aporte por participante | Disponible |
| Registrar varios aportes parciales | Disponible |
| Cubrir varias compras del mismo caso automáticamente | Disponible |
| Cubrir cuotas antiguas automáticamente | Disponible |
| Seleccionar una compra específica para un aporte | No disponible |
| Seleccionar una cuota específica | No disponible |
| Distribuir un aporte entre diferentes casos | No disponible |
| Distribuir un aporte entre diferentes participantes | No disponible |
| Destinar dinero de un aporte a varias tarjetas | Disponible |
| Mantener un remanente independiente del caso | No disponible |
| Identificar una recepción bancaria única distribuida entre casos | No disponible |
| Idempotencia de operaciones financieras | No disponible |
| Historial formal de reversión | No disponible |

### Edición y eliminación

Existe una diferencia importante entre ambos tipos de caso.

- **Compra compartida:** permite eliminar aportes y destinos con confirmación.
- **Tasa cero:** permite editar y eliminar tanto aportes como abonos a tarjeta.

Al eliminar aportes, las claves foráneas eliminan también sus destinos vinculados. Los saldos se recalculan con los registros restantes.

Este mecanismo corresponde a eliminación física. El sistema carece de movimientos compensatorios y de un historial formal que conserve el registro original de una reversión.

Referencias: [SharedCaseDetail.tsx:134](features/recordatorios/components/SharedCaseDetail.tsx:134), [InstallmentCaseDetail.tsx:198](features/recordatorios/components/InstallmentCaseDetail.tsx:198) y [remindersService.ts:269](features/recordatorios/services/remindersService.ts:269).

---

## E. Riesgos de integridad financiera

Los siguientes riesgos se deducen del código y del SQL local. Su ocurrencia en datos reales no ha sido comprobada.

| Riesgo | Prioridad | Hallazgo |
|---|---|---|
| Aportes duplicados | Alta | Cada inserción genera un UUID nuevo. |
| Escrituras incompletas | Alta | Los pagos directos requieren dos peticiones independientes. |
| Sobreasignación concurrente | Alta | Los límites se validan principalmente en el navegador. |
| Relaciones inconsistentes | Alta | Las claves foráneas simples permiten referencias incompatibles entre casos. |
| Excedentes que compensan otras deudas visualmente | Alta | El total pendiente del caso se calcula con importes agregados. |
| Edición de aportes ya utilizados | Alta | Puede reducirse un aporte por debajo del dinero previamente destinado. |
| Pérdida de trazabilidad | Alta | Existen eliminaciones físicas y en cascada. |
| Redondeos | Media | Parte de los cálculos utiliza `number` y tolerancias decimales. |
| Identificación de personas | Media | Se agrupan por nombres normalizados. |

### E.1. Atomicidad actual

En `createPayment()` sucede lo siguiente cuando el pago es directo a tarjeta:

1. Se inserta el aporte.
2. Se intenta insertar el destino a tarjeta.
3. Si la segunda operación falla, se intenta eliminar el aporte original.

Esta compensación se realiza mediante otra petición y puede fallar también.

En `updatePayment()` la situación es más delicada. Primero se actualiza el aporte, después se eliminan destinos anteriores y finalmente se crea el nuevo destino cuando corresponde. Un error intermedio puede dejar información parcialmente actualizada.

Referencia: [remindersService.ts:245](features/recordatorios/services/remindersService.ts:245).

### E.2. Duplicados y concurrencia

El hook utiliza el estado `saving` y los formularios deshabilitan varios botones durante el guardado.

Esta protección reduce envíos repetidos desde la interfaz. Dos pestañas, una respuesta de red perdida o un reintento pueden producir inserciones independientes.

El SQL define claves primarias UUID, pero carece de una clave de idempotencia para identificar la misma operación financiera.

Referencias: [useSharedPurchases.ts:95](features/recordatorios/hooks/useSharedPurchases.ts:95) y [recordatorios_compras.sql:71](supabase/recordatorios_compras.sql:71).

### E.3. Validación de propiedad

Las políticas RLS verifican que el `owner_id` de cada fila coincida con `auth.uid()`.

Las relaciones utilizan identificadores individuales, sin restricciones compuestas que garanticen simultáneamente la pertenencia al mismo propietario y caso. Esto requiere una validación adicional para operaciones distribuidas.

Referencia: [recordatorios_compras.sql:139](supabase/recordatorios_compras.sql:139).

### E.4. Saldos agregados

`caseTotals()` calcula el pendiente total restando todos los aportes de todas las cantidades asignadas del caso y limitando el resultado a cero.

Por ello, un excedente de un participante puede reducir el pendiente global aunque otro participante todavía mantenga una deuda individual.

El nuevo cálculo debería sumar las obligaciones pendientes individuales y mantener los excedentes identificados por separado.

Referencia: [utils.ts:164](features/recordatorios/utils.ts:164).

---

## F. Diseño mínimo recomendado

### F.1. Recepción principal con aportes vinculados

Recomiendo crear una entidad principal que represente el ingreso real de dinero y aprovechar `reminder_shared_payments` para representar las asignaciones a las obligaciones existentes.

```mermaid
flowchart TD
    R["Recepción bancaria — $150.00"]
    R --> A["Compra A · cuota 3<br/>$50.00"]
    R --> B["Compra B · cuota 2<br/>$35.00"]
    R --> C["Compra C · cuota 5<br/>$40.00"]
    R --> D["Remanente disponible<br/>$25.00"]
    A -. "Abono posterior confirmado" .-> T["Tarjeta correspondiente"]
    B -. "Abono posterior confirmado" .-> T2["Tarjeta correspondiente"]
    C -. "Abono posterior confirmado" .-> T3["Tarjeta correspondiente"]
```

Cada aporte vinculado conservaría su caso y participante, añadiendo la identificación de la recepción principal, la compra y la cuota.

Así se reutiliza la relación actual entre aportes y destinos de fondos.

### F.2. Aplicación al escenario solicitado

| Destino | Monto |
|---|---:|
| Compra A, cuota 3 | $50.00 |
| Compra B, cuota 2 | $35.00 |
| Compra C, cuota 5 | $40.00 |
| **Total distribuido** | **$125.00** |
| **Remanente sin asignar** | **$25.00** |
| **Total recibido** | **$150.00** |

Inmediatamente después de confirmar la recepción, el estado sería:

| Indicador | Importe |
|---|---:|
| Dinero recibido en cuenta | $150.00 |
| Aplicado a responsabilidades de participantes | $125.00 |
| Pendiente de asignar | $25.00 |
| Abonado a tarjetas | $0.00 |
| Dinero recibido todavía sin abonar a tarjetas | $150.00 |

Las tres obligaciones seleccionadas reducen su saldo respectivamente en $50.00, $35.00 y $40.00, siempre que cuenten con suficiente saldo pendiente.

El dinero permanece registrado en la cuenta receptora hasta que el dueño confirme un movimiento posterior.

### F.3. Coexistencia de aplicación manual y automática

Propongo distinguir dos modalidades utilizando los campos existentes y los nuevos campos de destino.

| Modalidad | Comportamiento |
|---|---|
| Automática | Cubre las obligaciones más antiguas del participante dentro del caso. |
| Manual | Cubre exclusivamente las compras y cuotas elegidas por el dueño. |

El cálculo unificado debería seguir este orden:

1. Generar las obligaciones de cada participante.
2. Aplicar los aportes con destino explícito.
3. Aplicar los aportes históricos o automáticos a los saldos que permanezcan pendientes.
4. Mantener el excedente correspondiente identificado.
5. Calcular los estados individuales, mensuales y por caso.

Los aportes manuales deben quedar excluidos del fondo que se distribuye automáticamente, evitando su contabilización doble.

Para altas nuevas, el saldo elegible de cada destino debe descontar tanto los aportes explícitos como la cobertura automática existente. Esto impide seleccionar cuotas que ya aparezcan pagadas.

Conviene fijar un desempate estable por fecha de vencimiento, fecha de compra, ID de compra y número de cuota. Su introducción deberá contrastarse con los calendarios históricos.

### F.4. Diferentes participantes y tarjetas

La arquitectura propuesta admite compras de casos y tarjetas diferentes.

Cada asignación debe identificar al participante responsable de esa obligación mediante su UUID existente.

El depositante y el participante beneficiado pueden tener identidades distintas si el dueño aprueba que una persona pague obligaciones de otra. El modelo debe conservar ambos datos para mantener trazabilidad.

Las tarjetas de destino se obtendrán de las compras vinculadas. El abono posterior deberá respetar esa relación.

---

## G. Cambios necesarios en base de datos

### G.1. Evaluación del esquema existente

El esquema actual permite registrar tres aportes independientes de $50.00, $35.00 y $40.00.

Sin embargo, esas filas carecerían de una referencia estructurada común al ingreso de $150.00, de un destino exacto por cuota y de un remanente independiente de los casos.

Una ampliación del esquema resulta necesaria para cumplir todos los requisitos.

### G.2. Nueva tabla propuesta

Nombre provisional `reminder_payment_receipts`.

| Campo conceptual | Finalidad |
|---|---|
| `id` | UUID único de la recepción. |
| `owner_id` | Propietario de la operación. |
| `operation_id` | Identificador de idempotencia. |
| `account_id` | Cuenta receptora existente. |
| `payer_name` | Identidad informada del depositante. |
| `amount` | Monto total recibido. |
| `received_at` | Fecha de recepción. |
| `notes` | Referencia o información adicional. |
| `created_at` | Momento del registro. |
| `status` | Estado de la operación, incluida una posible anulación. |

El nombre del depositante se conservaría como dato de la operación seleccionada. Los participantes responsables seguirían identificándose mediante sus registros existentes.

El remanente puede calcularse como la diferencia entre el monto de la recepción y la suma de asignaciones vigentes.

### G.3. Ampliación de tablas existentes

| Tabla | Cambio propuesto |
|---|---|
| `reminder_shared_payments` | Añadir `receipt_id`, `purchase_id` e `installment_number`, opcionales para compatibilidad histórica. |
| `reminder_payment_receipts` | Crear la recepción principal con su clave única de operación. |
| `reminder_fund_allocations` | Conservar la relación con el aporte, añadiendo identificación idempotente para nuevas operaciones a tarjeta. |

Una compra compartida puede utilizar simplemente su ID de compra como destino. Una compra a tasa cero requiere también su número de cuota.

Las referencias financieras nuevas necesitan restricciones que impidan la eliminación accidental de una compra, participante o cuenta cuando esta forme parte de una operación vigente.

### G.4. Exactitud monetaria

La base local ya define importes con `numeric(12,2)`.

Para las nuevas operaciones recomiendo:

- Convertir los importes introducidos a centavos enteros.
- Rechazar valores negativos, inválidos o con más de dos decimales.
- Validar los límites nuevamente dentro de la transacción.
- Reutilizar la precisión decimal de las columnas existentes.

La igualdad del escenario debe comprobarse exactamente:

`15000 = 5000 + 3500 + 4000 + 2500`

El mismo cálculo debe utilizarse al validar cada saldo pendiente.

Las diferencias históricas de redondeo que ya existen requieren una política definida antes de cambiar su tratamiento.

### G.5. Función RPC transaccional

Recomiendo una función con el nombre provisional `register_distributed_payment`.

**Contrato conceptual de entrada**

- Identificador único de operación.
- Persona que entrega el dinero.
- Cuenta receptora.
- Fecha y monto recibido.
- Lista de asignaciones.
- Remanente esperado.
- Notas opcionales.

Cada asignación contendría el caso, participante, compra, cuota cuando corresponda y monto.

**Responsabilidades**

1. Obtener la identidad autenticada mediante `auth.uid()`.
2. Comprobar la existencia de la operación.
3. Validar la propiedad de la cuenta y todos los destinos.
4. Comprobar la coherencia entre casos, compras y participantes.
5. Bloquear las obligaciones afectadas durante la transacción.
6. Recalcular sus saldos utilizando los datos vigentes.
7. Validar importes y suma total.
8. Registrar la recepción.
9. Registrar sus asignaciones.
10. Devolver el identificador y resultado completo.

**Resultado esperado**

| Situación | Resultado |
|---|---|
| Operación válida | Recepción y asignaciones confirmadas. |
| Validación incorrecta | Rechazo completo. |
| Reintento idéntico | Devuelve la operación ya registrada. |
| Misma clave con información diferente | Rechaza por conflicto de idempotencia. |
| Fallo intermedio | Reversión completa de la transacción. |

### G.6. Concurrencia

La solución inicial puede utilizar un bloqueo transaccional por propietario para serializar las escrituras financieras del módulo.

Es una estrategia sencilla para un portal personal y evita introducir una infraestructura adicional.

Todas las operaciones que puedan alterar las obligaciones afectadas deben respetar este mismo mecanismo, incluidas las escrituras heredadas, los cambios de distribución de compras y las eliminaciones. De otro modo, esas operaciones podrían interferir durante una distribución nueva.

Los controles críticos deben estar protegidos en la base de datos mediante RPC, restricciones o validaciones equivalentes, evitando que una escritura directa los eluda.

### G.7. Pago posterior a tarjeta

Propongo una operación RPC independiente para el abono efectivo a tarjeta.

Esta recibiría el identificador de operación, la fecha del abono, la tarjeta y los aportes que financian ese movimiento.

Validaría:

- El dinero disponible en cada aporte.
- La tarjeta correspondiente.
- Los movimientos previos.
- La identidad del propietario.
- La idempotencia del abono real.

Se reutilizaría `reminder_fund_allocations`. Los abonos financiados por asignaciones explícitas deberán reflejarse en las cuotas específicas relacionadas.

### G.8. Correcciones y reversión futura

Una recepción confirmada debería conservar su identidad y sus movimientos vinculados.

Propongo permitir:

- Reasignar dinero todavía disponible mediante una operación confirmada.
- Revertir asignaciones que todavía carezcan de abonos vinculados.
- Registrar operaciones compensatorias cuando ya exista un movimiento a tarjeta.

Durante la primera implementación puede bloquearse la edición directa y eliminación de los nuevos movimientos hasta incorporar una reversión transaccional completa.

---

## H. Cambios necesarios en frontend y servicios

| Área | Modificación propuesta |
|---|---|
| `types.ts` | Incorporar recepciones y destinos explícitos. |
| `remindersService.ts` | Consultar recepciones e invocar las RPC. |
| `useSharedPurchases.ts` | Administrar el registro, confirmación, reintento y actualización. |
| `utils.ts` | Unificar el cálculo de aplicación automática y manual. |
| `personBalances.ts` | Obtener obligaciones individuales y pendientes actuales del cálculo unificado. |
| `SharedPurchasesDashboard.tsx` | Incorporar el acceso al registro distribuido. |
| `PersonBalancesView.tsx` | Permitir iniciar un aporte desde una persona seleccionada. |
| `InstallmentCaseDetail.tsx` | Mostrar los destinos específicos y su avance a tarjeta. |
| `SharedCaseDetail.tsx` | Integrar aportes vinculados y sus restricciones de edición. |

Recomiendo extraer el cálculo de progreso actualmente contenido dentro de `InstallmentCaseDetail.tsx` hacia una utilidad del dominio.

Esto permitiría utilizar las mismas obligaciones y asignaciones en el calendario, los saldos por persona, la vista global y el formulario de distribución.

---

## I. Propuesta de interfaz

Incorporaría un botón **+ Registrar aporte distribuido** en la pantalla principal de Compras con tarjeta de crédito.

La vista «Por persona» también podría abrir el formulario con la persona preseleccionada.

### Paso 1. Registrar la recepción

- Persona que entrega el dinero.
- Fecha.
- Monto recibido.
- Cuenta bancaria receptora.
- Referencia o nota opcional.

### Paso 2. Distribuir el dinero

Mostrar las obligaciones disponibles con su caso, compra, tarjeta, responsable, número de cuota, vencimiento y saldo pendiente.

Una representación del formulario sería:

| Destino | Monto a asignar |
|---|---:|
| Compra A · cuota 3 | $50.00 |
| Compra B · cuota 2 | $35.00 |
| Compra C · cuota 5 | $40.00 |

**Resumen actualizado**

| Concepto | Importe |
|---|---:|
| Recibido | $150.00 |
| Distribuido | $125.00 |
| Por asignar | $25.00 |

Los campos deben admitir montos parciales y mostrar cuánto quedará pendiente en cada obligación después de la distribución.

### Paso 3. Revisar y confirmar

La pantalla final mostraría la cuenta receptora, las asignaciones, el remanente y los importes pendientes de abonar a tarjeta.

El botón sería **Confirmar recepción de $150.00**.

Al pulsarlo, se utilizaría una única clave de idempotencia. Si se pierde la respuesta o se necesita reintentar, se conservaría esa clave.

### Paso 4. Abonar posteriormente a tarjeta

Desde el historial de recepciones se podría seleccionar el dinero disponible y registrar un abono efectivo.

Este movimiento requerirá su propia revisión y confirmación del propietario.

---

## J. Plan de implementación por pasos pequeños

| Etapa | Trabajo | Resultado verificable |
|---|---|---|
| 1.2 | Resolver las decisiones pendientes de diseño. | Reglas funcionales aprobadas. |
| 1.3 | Definir la migración mínima y los contratos RPC. | Esquema preparado para revisión. |
| 1.4 | Implementar recepción y asignaciones atómicas. | Registro múltiple consistente. |
| 1.5 | Implementar el cálculo unificado de obligaciones. | Convivencia automática y manual. |
| 1.6 | Integrar el servicio y hook. | Operaciones disponibles para la interfaz. |
| 1.7 | Construir el formulario de recepción distribuida. | Flujo usable con confirmación. |
| 1.8 | Integrar saldos, calendarios y abonos posteriores. | Trazabilidad completa. |
| 1.9 | Incorporar controles de corrección y reversión. | Historial financiero protegido. |
| 1.10 | Ejecutar pruebas en entorno aislado. | Validación técnica y funcional. |

Cada etapa puede revisarse independientemente antes de continuar.

---

## K. Matriz de pruebas y resultados esperados

Todos los escenarios utilizan los datos ficticios de la recepción de $150.00 y las compras A, B y C, con las variaciones necesarias para comprobar cada condición.

| ID | Prueba | Resultado esperado |
|---|---|---|
| P01 | Distribuir la totalidad de la recepción. | Asignaciones por $150.00 y remanente de $0.00. |
| P02 | Distribuir $125.00. | Remanente de $25.00. |
| P03 | A, B y C pertenecen a casos diferentes. | Una recepción vinculada a los tres casos. |
| P04 | Seleccionar cuotas no consecutivas. | Solo disminuyen los saldos de las cuotas elegidas. |
| P05 | Asignar un monto mayor al saldo de un destino. | Rechazo completo. |
| P06 | Distribuir más de los $150.00 recibidos. | Rechazo completo. |
| P07 | Repetir la solicitud con la misma clave. | Se conserva una única recepción. |
| P08 | Reutilizar la clave modificando algún importe. | Conflicto de idempotencia. |
| P09 | Confirmar simultáneamente la misma operación desde dos pestañas. | Una única operación persistida. |
| P10 | Confirmar operaciones distintas sobre las mismas obligaciones. | Validación del saldo actualizado antes de registrar cada operación. |
| P11 | Provocar un error después de insertar la recepción. | Ninguna escritura parcial persiste. |
| P12 | Registrar únicamente el ingreso bancario. | Abonado a tarjeta permanece en $0.00. |
| P13 | Registrar posteriormente el abono de $50.00 de la compra A. | El importe se refleja en la tarjeta y cuota correspondiente. |
| P14 | Reintentar ese abono a tarjeta. | Se conserva un único abono. |
| P15 | Asignar posteriormente el remanente. | El remanente disminuye sin duplicar la recepción. |
| P16 | Consultar aportes históricos. | Conservan sus importes y comportamiento automático. |
| P17 | Combinar aportes históricos y explícitos. | Cada centavo se contabiliza una sola vez. |
| P18 | Seleccionar una compra de otro propietario. | Operación rechazada. |
| P19 | Seleccionar un participante ajeno al caso. | Operación rechazada. |
| P20 | Utilizar una cuenta de otro propietario. | Operación rechazada. |
| P21 | Seleccionar una cuota inexistente. | Operación rechazada. |
| P22 | Eliminar una compra vinculada a una recepción vigente. | La restricción protege la trazabilidad financiera. |
| P23 | Cancelar antes de confirmar. | No se produce ningún movimiento. |
| P24 | Seleccionar una tarjeta diferente a la compra para un abono explícito. | Operación rechazada. |

### Comandos reales disponibles

Según [package.json](package.json), el repositorio dispone de los siguientes comandos.

| Comando | Propósito |
|---|---|
| `npm run lint` | Verificación ESLint. |
| `npm run build` | Compilación de producción de Next.js. |
| `npm run dev` | Entorno de desarrollo local. |

No existe un script `test` configurado en `package.json` ni se identificó una suite automatizada específica del dominio.

Para las etapas posteriores será necesario disponer de pruebas del cálculo financiero y un entorno descartable de Supabase para validar atomicidad, concurrencia y permisos.

**Estado de las pruebas:** todos los escenarios están propuestos y pendientes de ejecución.

---

## L. Preguntas que requieren decisión del dueño

### 1. ¿Una persona puede pagar obligaciones de otra persona?

**Recomendación:** permitirlo mediante selección y confirmación explícitas, conservando quién entregó el dinero y quién recibió el beneficio.

### 2. ¿Se pueden seleccionar cuotas futuras aunque existan cuotas anteriores pendientes?

**Recomendación:** sí. La selección manual debe respetar exactamente la instrucción del dueño.

### 3. ¿El remanente puede distribuirse posteriormente entre otros casos?

**Recomendación:** sí. Debe conservarse vinculado a la recepción original y requerir confirmación para cada nueva distribución.

### 4. ¿La primera versión debe admitir compras compartidas y a tasa cero?

**Recomendación:** admitir ambas. Para compras compartidas se seleccionaría la compra y el participante. Para tasa cero se añadiría el número de cuota.

### 5. ¿Los aportes Automáticos deben seguir cubriendo primero las obligaciones más antiguas?

**Recomendación:** conservar ese comportamiento para los aportes históricos y los registrados mediante la modalidad automática.

### 6. ¿Se permitirá distribuir dinero hacia casos cerrados?

**Recomendación:** exigir que el caso sea reabierto previamente.

### 7. ¿Cómo deben identificarse personas con el mismo nombre en diferentes casos?

**Recomendación:** reutilizar la vista agrupada por persona y mostrar los casos y participantes concretos para que el dueño confirme su identidad.

### 8. ¿Cómo deben corregirse las recepciones ya utilizadas?

**Recomendación:** utilizar reversión y movimientos compensatorios cuando existan abonos posteriores. Bloquear durante la primera versión las eliminaciones directas de recepciones confirmadas.

### 9. ¿Se debe admitir el registro de una recepción sin asignaciones iniciales?

**Recomendación:** sí. Todo el monto quedaría disponible para su distribución posterior.

### 10. ¿Cómo manejar las diferencias de centavos existentes?

**Recomendación:** conservar los importes históricos y utilizar las responsabilidades individuales como límite de asignación. Cualquier ajuste necesario para el abono real a tarjeta debe quedar explícitamente identificado.

### 11. ¿Los aportes actuales deben incorporarse al nuevo historial de recepciones?

**Recomendación:** mantenerlos compatibles como registros históricos. Una migración que agrupe recepciones antiguas requeriría evidencia de que corresponden al mismo ingreso bancario.

---

## M. Archivos que eventualmente habría que modificar

### Archivos existentes

- [features/recordatorios/types.ts](features/recordatorios/types.ts)
- [features/recordatorios/utils.ts](features/recordatorios/utils.ts)
- [features/recordatorios/personBalances.ts](features/recordatorios/personBalances.ts)
- [features/recordatorios/services/remindersService.ts](features/recordatorios/services/remindersService.ts)
- [features/recordatorios/hooks/useSharedPurchases.ts](features/recordatorios/hooks/useSharedPurchases.ts)
- [features/recordatorios/components/SharedPurchasesDashboard.tsx](features/recordatorios/components/SharedPurchasesDashboard.tsx)
- [features/recordatorios/components/PersonBalancesView.tsx](features/recordatorios/components/PersonBalancesView.tsx)
- [features/recordatorios/components/InstallmentCaseDetail.tsx](features/recordatorios/components/InstallmentCaseDetail.tsx)
- [features/recordatorios/components/SharedCaseDetail.tsx](features/recordatorios/components/SharedCaseDetail.tsx)
- [supabase/recordatorios_compras.sql](supabase/recordatorios_compras.sql)
- [context/contexto.md](context/contexto.md)

### Archivos nuevos propuestos

| Archivo provisional | Finalidad |
|---|---|
| `supabase/recordatorios_aportes_distribuidos.sql` | Migración incremental y funciones transaccionales. |
| `features/recordatorios/components/DistributedPaymentForm.tsx` | Formulario de recepción y distribución. |
| `features/recordatorios/components/PaymentReceiptsView.tsx` | Historial de recepciones y remanentes. |

Los nombres y la cantidad definitiva de archivos se resolverán al aprobar el diseño.

---

## Conclusión

La alternativa recomendada consiste en incorporar una recepción principal, reutilizar los aportes existentes como asignaciones específicas y conservar `reminder_fund_allocations` como registro de los movimientos posteriores del dinero.

Esta arquitectura permite disponer de una sola recepción de $150.00, distribuir $125.00 entre las tres cuotas indicadas, conservar los $25.00 restantes y registrar posteriormente cada abono real a tarjeta.

Es compatible con el enfoque modular actual y puede implementarse utilizando las capacidades transaccionales de Supabase sin añadir servicios externos ni dependencias.

### Estado de la etapa

- Archivos creados, modificados o eliminados: **0**.
- Árbol de trabajo final: **limpio**.
- Consultas a producción y ejecuciones SQL: **0**.
- Build, lint y pruebas: pendientes por alcance de esta etapa.
- Implementación: pendiente de aprobación.

**Etapa 1.1 completada. Quedo a la espera de tu aprobación y de las decisiones de la sección L antes de avanzar.**