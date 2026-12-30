# Contexto actual de `cronograma-udb`

Fotografía comprobada contra el repositorio. El código vigente prevalece si este documento queda desactualizado.

## Identidad del proyecto

`cronograma-udb` es un portal personal privado para gestión académica, financiera y doméstica. La pantalla `/modulos` registra y presenta módulos independientes; cada uno conserva ruta, dominio, lógica e identidad visual propios, sin una navegación global que invada sus flujos.

## Stack comprobado

- Next.js 16.1.6 con App Router y React/React DOM 19.2.3.
- TypeScript 5, modo `strict`, resolución `bundler` y alias `@/*` hacia la raíz.
- Tailwind CSS 4 mediante `@tailwindcss/postcss` 4.
- Supabase JS `@supabase/supabase-js` ^2.93.3 para autenticación y datos.
- ESLint 9 con `eslint-config-next` 16.1.6 (`core-web-vitals` y TypeScript).

## Restricciones de operación

El proyecto debe seguir siendo compatible con Supabase Free y Vercel Hobby/Free. Se prefieren soluciones ligeras y no se deben asumir recursos de pago ni añadir servicios de plataforma innecesarios.

Cuando se soliciten comandos para publicar cambios en Vercel, entregarlos en un único bloque de tres líneas, listo para copiar: `git add` con rutas acotadas, `git commit -m` siguiendo el estilo existente y `git push origin main`.

En este entorno WSL2, el sandbox de Codex puede fallar tras reiniciar por el montaje `/mnt/wslg/distro`. `bubblewrap` ya está instalado; desmontar temporalmente solo esa ruta permitió volver a usar el sandbox. El montaje reaparece al reiniciar WSL: comprobarlo y pedir autorización antes de repetir la operación, sin desmontar otras rutas ni desactivar el sandbox.

## Arquitectura actual

- `app/` define el layout y las rutas. Las cinco páginas de módulo son capas delgadas que montan `ModuleShell` y el dashboard del dominio.
- `features/<modulo>/` concentra tipos, constantes cuando aplican, componentes, un hook orquestador y un service. Los hooks gestionan sesión, estado, acciones y datos derivados.
- Los services contienen las consultas a tablas Supabase; los componentes visuales no importan el cliente global ni consultan tablas directamente.
- `lib/supabaseClient.ts` crea de forma perezosa un cliente Supabase de navegador. `lib/moduleAccess.ts` resuelve la restricción de cuentas exclusivas del salón. `lib/week.ts` y `lib/dineroTanque.ts` contienen utilidades compartidas puntuales.
- `config/modules.ts` es el registro central de los módulos visibles, sus rutas, textos, acentos y la marca `salonOnly`.

## Rutas y módulos existentes

Además de los módulos, `/` redirige a `/login`; `/login` autentica con correo/contraseña; y `/modulos` es el selector del portal.

### Cronograma

- Ruta y registro: `Cronograma`, `/cronograma`; dominio `features/cronograma/`.
- Ensamblador, hook y service: `CronogramaDashboard`, `useCronograma`, `cronogramaService.ts`.
- Tablas: `uni_subjects` y `uni_events`. No hay un archivo SQL para ellas en `supabase/`.
- Función: calendario académico semanal por materias, con actividades de uno o varios días; permite crear, editar y eliminar eventos y navegar semanas.
- La opción `Gestionar materias` permite crear, editar y ordenar materias. Eliminar una materia borra también sus actividades, y `Limpiar todo el cronograma` elimina todas las materias y actividades del usuario tras confirmación. No conserva ciclos ni historial y ya no existe una lista fija de materias iniciales.

### Dinero Tanque

- Ruta y registro: `Dinero Tanque`, `/dinero-tanque`; dominio `features/dinero-tanque/`.
- Ensamblador, hook y service: `DineroTanqueDashboard`, `useTankBudget`, `tankBudgetService.ts`.
- Tablas: `tank_budgets` y `tank_expenses`.
- Función: define un fondo, registra y elimina gastos, calcula disponible, total gastado y desglose por categoría, y muestra historial. Incluye migración única de datos heredados desde `localStorage` cuando el usuario aún no tiene datos remotos.

### Spotify Familiar

- Ruta y registro: `Spotify Familiar`, `/spotify-familiar`; dominio `features/spotify-familiar/`.
- Ensamblador, hook y service: `SpotifyFamilyDashboard`, `useSpotifyFamily`, `spotifyFamilyService.ts`.
- Tablas: `spotify_family_members` y `spotify_family_payments`.
- Función: administra miembros, cuota mensual, mes de inicio y estado activo; presenta matriz mensual, pendientes y totales; registra pagos manuales o rápidos al pendiente más antiguo y permite eliminar miembros o pagos. Su vista para compartir genera una tarjeta compacta para captura con todos los miembros activos —y destaque opcional— o únicamente la cuenta de una persona; el estado individual representa gráficamente cada mes pagado, parcial o pendiente, además de la cuota y el saldo, sin controles administrativos.

- La integración de Dot publicada en `main` (commit `7f8fb66`) permite proponer depósitos Spotify exclusivos o combinados con Recordatorios. La aprobación conjunta permanece en Recordatorios y conserva la referencia y el depósito íntegro; la porción Spotify se aplica a las mensualidades pendientes más antiguas sin sobrepago, utilizando la cuota vigente y admitiendo parciales como el módulo manual. Solo la parte de Recordatorios crea una recepción con su remanente. La migración incremental `supabase/recordatorios_dot_spotify.sql` mantiene la atomicidad y no concede escrituras Spotify a Dot. Guía y prueba aislada en `supabase/tests/recordatorios-dot/README.md`.

### Pretty Salon

- Ruta y registro: `Pretty - Salon de belleza`, `/pretty-escritorio`; dominio `features/pretty-salon/`.
- Ensamblador, hook y service: `PrettySalonDashboard`, `usePrettySalon`, `prettySalonService.ts`.
- Tablas: `pretty_salon_transactions`, `pretty_salon_cash_transfers`, `pretty_salon_expense_payments`, `pretty_salon_loan_movements`, `pretty_salon_team_members` y `pretty_salon_settlements`; esta última se instala mediante un SQL separado.
- Función: panel de ingresos, gastos, caja, transferencias, pagos de gastos, préstamos, clientes, catálogo base de servicios y reportes mensuales. Gestiona movimientos pagados o pendientes y conserva migración de datos heredados desde `localStorage`.
- Caja arrastra automáticamente los saldos por efectivo y cuenta bancaria desde octubre de 2026: octubre inicia sin saldos previos, noviembre recibe el sobrante de octubre y los meses siguientes acumulan desde ese corte. Los meses anteriores conservan su cálculo mensual sin arrastre. Muestra el saldo inicial y los movimientos del mes seleccionado, incluyendo traslados, préstamos y reposiciones; excluye movimientos posteriores al mes y abonos por donación. El Cuadre usa estos saldos acumulados. El arrastre es calculado, sin crear ingresos adicionales; los indicadores y reportes de utilidad conservan su cálculo mensual.
- La sección adicional `Cuadre` ofrece un asistente móvil de seis pasos: conteo, conciliación guiada, pagos fijos, reposición y salario, abono a tarjeta y comprobación final. Antes de crear el cuadre pide confirmar que ingresos y gastos están registrados. La navegación lleva al encabezado de cada paso. La conciliación muestra el traslado físico cuando aplica y permite registrar movimientos omitidos con la diferencia sugerida como monto; no permite iniciar pagos hasta cuadrar efectivo y banco. Los pagos fijos pendientes aparecen antes de los registrados. En el paso salarial se debe reponer primero todo el dinero prestado: puede descontarse del salario quincenal de $300 como adelanto, o registrarse recibido en efectivo/cuenta, lo que aumenta ese disponible. Se muestra el salario líquido pendiente y se permiten pagos parciales según el saldo por medio. Cancelar un cuadre activo guarda su avance y permite retomarlo; el historial se oculta mientras está activo. La primera quincena usa fecha contable 15 y la segunda el último día del mes; la fecha real del cierre se conserva por separado. Solo puede existir un cuadre por mes/quincena. El rol `owner` puede reabrirlo o eliminarlo junto con todos los movimientos vinculados mediante una operación atómica; los movimientos ajenos al cuadre no se alteran.
- Integración Dot de Pretty Salon publicada desde `main` (commit `2e7edda`), con 539 movimientos históricos verificados dentro del equipo. La captura JSON compacta se publicó en `main` (commit `48eb407`). El botón único tras la confirmación en el chat y la verificación del movimiento vigente, modificado o eliminado se publicaron en `main` (commit `4ee2ac3`), con migración `supabase/pretty_salon_dot_estado.sql`; Erick confirmó la reactivación del permiso y el uso de Dot en producción. Las operaciones originales se conservan y no se recrean con la misma clave. El acceso reutiliza el rol `reminder_dot` y añade permiso independiente `reminder_dot_private.salon_permissions`. Las RPC de `supabase/pretty_salon_dot.sql` consultan pendientes y permiten ingresos, gastos, traslados, abonos, retiros/reposiciones y cobro de ingresos pendientes mediante resumen validado, clave idempotente y auditoría. No concede acceso a tablas ni operaciones de cuadre. La caja y asignación de abonos conservan los cálculos actuales; Dot no puede registrar sobre periodos cerrados o en revisión. El flujo de confirmación en el chat depende de Dot, sin verificación independiente de ChatGPT en Supabase. Guía en `supabase/tests/pretty-salon-dot/README.md`.
- Identidad visual: usa su propio dashboard y navegación interna; la página pasa `chrome={false}` a `ModuleShell` para omitir el encabezado y contenedor visual estándar.

### Recordatorios

- Ruta y registro: `Recordatorios`, `/prestamos`; dominios `features/recordatorios/` y `features/prestamos/`.
- Presenta dos vertientes independientes: `Cosas prestadas`, que conserva el comportamiento anterior, y `Compras con tarjeta de crédito` para compras compartidas.
- Cosas prestadas usa `LoansDashboard`, `useLoans`, `loansService.ts` y la tabla `personal_loans`. Separa préstamos activos del historial de devueltos. Las categorías son una lista cerrada e incluyen `No lo sé`; los activos sin categoría tienen vista propia y pueden reclasificarse después.
- La búsqueda cubre objeto, persona y notas. Los activos admiten filtro por categoría, edición, marcado como devuelto y eliminación; el historial permite restaurar o eliminar.
- No existe fecha esperada de devolución ni estado vencido: solo `active` y `returned`, con fecha real de devolución.
- El formulario inicia oculto y se abre con `+ Registrar préstamo`. La fecha inicial del préstamo se construye con año, mes y día locales del navegador, no mediante una conversión UTC.
- Compras con tarjeta usa `SharedPurchasesDashboard`, `useSharedPurchases` y `remindersService.ts`, pero ofrece dos tipos de caso separados: `Compra compartida` y `Compra a tasa cero`. Los registros creados antes de esta separación conservan automáticamente el tipo compartido.
- Compra compartida usa `SharedCaseForm` y `SharedCaseDetail`. Un caso individual asigna el 100 % a su único responsable. Los casos grupales conservan su reparto equitativo, `Yo` opcional y las compras adicionales se asignan a los mismos participantes.
- `SharedPurchaseForm` reutiliza la vista previa del servidor para crear, añadir y editar compras compartidas. Con tarjeta propone los días 15 y 30 posteriores a la compra hasta el pago estimado inclusive, ajustando febrero. Si no hay quincena, usa el pago al banco. Sin tarjeta ofrece dos sugerencias editables. Las oportunidades son alternativas sobre la misma obligación. Tasa cero conserva su calendario mensual.
- Su detalle muestra por persona el total asignado, el estado del aporte como «Pagó» o «Pendiente» y lo abonado a TC por tarjeta. El resumen del caso también presenta el total abonado a TC, derivado de los destinos registrados. En ambos tipos de caso, el pendiente total es la suma de los saldos pendientes individuales; el excedente de un participante permanece en su caso y no compensa obligaciones de otros participantes.
- La vista `Por persona` lista y busca a todos los participantes de casos abiertos, agrupados por nombre sin distinguir mayúsculas ni espacios sobrantes. Destaca lo que deben actualmente: en tasa cero incluye cuotas pendientes de meses anteriores y del mes actual, aunque aún no haya llegado el día de vencimiento; en compras compartidas incluye el saldo de las compras ya realizadas. Muestra por caso y en conjunto el pendiente actual, el total pendiente con cuotas futuras, las cuotas futuras y lo abonado, y enlaza cada detalle. Incluye personas con saldo cero; los casos cerrados no entran en el resumen.
- Compra a tasa cero usa `InstallmentCaseForm` y `InstallmentCaseDetail`. Cada compra registra tarjeta, fecha, monto, número de cuotas, primera cuota y distribución total personalizada; `Yo` es opcional. Cada compra conserva su calendario y las cuotas coincidentes se acumulan por mes y tarjeta sin alterar cuotas anteriores.
- En tasa cero los aportes se aplican primero a las cuotas más antiguas. Pueden recibirse en una cuenta bancaria propia, quedando pendientes de abonar, o pagarse directamente a la tarjeta; el pago directo registra simultáneamente el aporte y su abono a la TC.
- En la versión manual publicada de aportes distribuidos, la creación, edición y eliminación tradicionales usan las RPC `reminder_create_payment`, `reminder_update_payment` y `reminder_delete_payment`, con bloqueo común por propietario e idempotencia. Las correcciones reemplazan el destino automático del pago directo, conservan los independientes y rechazan importes insuficientes para financiarlos. Los vínculos financieros nuevos y las fuentes históricas reconstruidas requieren conciliación. La clave pendiente se conserva por acción y huella de la solicitud en `sessionStorage`. Los destinos independientes usan `reminder_create_allocation`, `reminder_update_allocation` y `reminder_delete_allocation` con el mismo bloqueo e idempotencia; verifican el saldo vigente del aporte, excluyen una sola vez el destino editado y protegen el historial financiero. Compartidas permite destinar a tarjeta, cuenta u otro; tasa cero, a tarjeta. Las RPC `reminder_preview_receipt` y `reminder_confirm_receipt` calculan y confirman en Supabase una recepción con asignación inicial opcional por compra y participante, desde la primera cuota pendiente, sin abonar a tarjeta. Exigen conciliación para fuentes heredadas sin cobertura atribuida o excedentes previos pendientes. La distribución recupera adelantos propios vinculados a la cuota, sin volver a abonar a TC. Las RPC `reminder_preview_distribution` y `reminder_confirm_distribution` permiten distribuir después el remanente de la misma recepción, descontando las aplicaciones vigentes y manteniendo una clave de operación propia. La versión manual publicada incluye panel de recepciones, repartos, historial paginado, abonos reales, adelantos, recuperación y reversión. Las lecturas agregadas muestran solo aplicaciones vigentes; el historial se consulta bajo demanda. Los aportes bancarios de responsables con cobertura nueva redirigen al panel manual.
- «Pagó directamente a mi TC» abre el panel distribuido desde el primer aporte. Se elige una compra de la tarjeta y del responsable. La RPC `reminder_direct_participant_payment` cubre las cuotas pendientes más antiguas de esa compra y registra el abono a TC en la misma transacción, sin recepción bancaria.
- Registra, edita y elimina tarjetas y cuentas bancarias. Las cuentas conservan nombre, banco y tipo; no intentan representar el saldo bancario real. Compras, casos, responsables, aportes y abonos también ofrecen edición o eliminación con confirmaciones y recálculo derivado.
- La vista para captura del flujo compartido mantiene su resumen grupal y destaque opcional; la de tasa cero conserva únicamente responsables y saldos. Ambas ocultan cuentas y movimientos privados.
- El calendario de tasa cero muestra por cuota quién pagó, quién abonó parcialmente y quién sigue pendiente. Los abonos a TC se aplican a la parte de la persona vinculada al aporte, empezando por sus cuotas más antiguas de esa tarjeta; no cubren visualmente la parte de otra persona. «A TC» aparece completo cuando las partes de todos los responsables están abonadas, aunque la cuota total difiera un centavo por el reparto independiente de redondeos. Los resúmenes mensuales muestran la cuota combinada cuando coinciden varias compras.

## Shells y componentes compartidos

- `PortalShell` envuelve el selector `/modulos`, muestra la identidad del portal o del salón, la sesión y acciones.
- `ModuleShell` proporciona por defecto fondo, ancho, tarjeta de encabezado y enlace de regreso a `/modulos`. Con `chrome={false}` devuelve solo un `main` y el contenido; Pretty Salon usa intencionalmente esta excepción.
- `components/ui/` contiene `Badge`, `Button`, `Card` y `PageHeader`, primitivas visuales compartidas y sin acceso a datos.
- Los componentes internos de Pretty Salon son compartidos solo dentro de ese dominio; no forman parte del UI global.

## Autenticación y acceso

- El cliente de navegador usa las variables públicas de URL y clave anónima de Supabase, sin copiar sus valores a este documento.
- `/login` usa `signInWithPassword`; una sesión existente lleva a `/modulos`. La raíz también redirige a `/login`, y cerrar sesión vuelve allí.
- `/modulos` y los hooks de cada dominio consultan la sesión en el cliente y redirigen al login si falta. Cronograma, Dinero Tanque, Spotify Familiar y Préstamos redirigen las cuentas configuradas como exclusivas del salón a `/pretty-escritorio`.
- `config/modules.ts` marca Pretty Salon como `salonOnly`: una cuenta exclusiva ve solo ese módulo en el selector. Una cuenta autenticada normal puede abrir Pretty Salon.
- En general los registros llevan `owner_id` igual al id del usuario y RLS limita el acceso al propietario.
- Pretty Salon es la excepción compartida: su SQL permite a correos registrados en `pretty_salon_team_members` seleccionar, actualizar y eliminar movimientos de otros propietarios. Las inserciones siguen exigiendo que `owner_id` sea el usuario autenticado.

## Supabase y SQL

Archivos existentes, no ejecutados durante esta revisión:

- `supabase/dinero_tanque.sql`: crea `tank_budgets` y `tank_expenses`.
- `supabase/spotify_family.sql`: crea `spotify_family_members` y `spotify_family_payments`.
- `supabase/pretty_salon.sql`: crea las cinco tablas originales del salón y la función de pertenencia al equipo.
- `supabase/pretty_salon_settlements.sql`: agrega el historial de cuadres quincenales, la función de rol propietario y sus políticas RLS; depende de haber ejecutado antes `pretty_salon.sql`.
- `supabase/personal_loans.sql`: crea `personal_loans`.
- `supabase/recordatorios_compras.sql`: crea y migra las ocho tablas `reminder_*` para tarjetas, cuentas bancarias, casos, responsables, compras con cuotas, distribuciones, aportes y abonos del dinero.
- `supabase/recordatorios_aportes_distribuidos.sql`: ampliación incremental dependiente de `recordatorios_compras.sql`, validada en PostgreSQL 14.25 descartable con datos ficticios y roles de Supabase emulados (`supabase/tests/validate_recordatorios_migration.sh`); aplicada en producción. Incorpora recepciones, aplicaciones por obligación, cobertura a tarjeta, operaciones idempotentes y vínculos para adelantos, recuperaciones y reversiones; protege las filas financieras nuevas y conserva las escrituras del formulario heredado. La vista previa `historicalReconstruction.ts` y la persistencia de prueba local comparan la cobertura histórica por cuota y mantienen separados crédito, fondos pendientes y exceso por tarjeta; el orden ambiguo requiere conciliación y la cobertura por compra de TC en compartidas es inferida. La reconstrucción selectiva se ejecutó en producción; los casos ambiguos conservan su historial legado.
- `supabase/recordatorios_crear_aporte.sql`: preparado después de los dos SQL anteriores, validado en el mismo entorno descartable. Crea la RPC de alta tradicional y el bloqueo transaccional común por propietario.
- `supabase/recordatorios_editar_eliminar_aporte.sql`: depende del SQL de creación; incorpora las RPC de corrección y eliminación tradicionales, con protección de vínculos financieros y reconstruidos, validación de importes y rollback de destinos. La transición publicada revocó las escrituras directas heredadas.
- `supabase/recordatorios_destinos_fondos.sql`: depende del SQL de edición y eliminación. Incorpora las RPC de destinos independientes con saldo por aporte, protección histórica e idempotencia. Estas RPC fueron validadas localmente y aplicadas en producción.
- `supabase/recordatorios_recepciones.sql`: depende de las migraciones anteriores. Define la vista previa sin escrituras y la confirmación atómica e idempotente, que devuelve una nueva propuesta si cambian los saldos. Las RPC de alta y edición de aportes tradicionales rechazan mezclar aportes heredados con aplicaciones confirmadas de un mismo participante/caso. Las RPC tradicionales y distribuidas comparten el bloqueo de propietario; el cierre de escrituras directas se instala mediante la migración de transición.
- `supabase/recordatorios_distribuciones.sql`: depende del SQL de recepciones, con el cálculo de cuotas, bloqueo de referencias y escritura de aplicaciones compartidos. Confirma distribuciones posteriores sobre la recepción existente, recalcula remanente y exige revisión cuando cambia. La validación completa se ejecuta en PostgreSQL local descartable.
- `supabase/recordatorios_abonos_reversiones.sql`: abonos propios o de asignaciones, pago directo del participante y reversión auditable sin abonos financiados ni cuotas posteriores dependientes. Las recuperaciones se confirman dentro de la recepción o distribución posterior.
- `supabase/recordatorios_lecturas_financieras.sql`: saldos agrupados y consultas paginadas de recepciones, aplicaciones y abonos. Los movimientos heredados individuales se consultan al abrir su caso.
- `supabase/recordatorios_transicion.sql`: operaciones de compras, casos, responsables y catálogos bajo bloqueo común y revocación de escrituras directas a las ocho tablas heredadas. Los cambios en calendarios de cuotas o referencias con historial protegido requieren conciliación. Instalado coordinadamente con el frontend publicado. La prueba integral local con Auth v2.180.0, PostgREST 12.2.12, PostgreSQL 14.25 y Chromium Headless pasó con datos ficticios, incluidos el rechazo HTTP de escrituras directas, reintentos tras respuesta perdida y aislamiento de dos usuarios.
- `supabase/recordatorios_oportunidades.sql`: migración incremental sobre la transición, aplicada en producción y confirmada por Erick. Añade `opportunities date[]` y fechas bancarias estimadas por compra. Una lista nula conserva el par histórico y una vacía significa que no hay fechas. `reminder_preview_opportunities` y `reminder_save_purchase` comparten el cálculo. Las ediciones de oportunidades usan versión y auditoría por propietario, incluso con historial protegido. Las pestañas anteriores deben recargarse antes de guardar compras compartidas. Pruebas en `supabase/tests/validate_recordatorios_migration.sh`.
- `supabase/recordatorios_dot_compras.sql`: Erick confirmó la migración en Supabase. Erick confirmó la publicación del bloque 5 en Vercel desde `main` (commit `b6e7a8b`). La consulta en producción mostró la entrada de compras de Dot y los pendientes de Recordatorios y Spotify. Queda pendiente verificar el circuito de una propuesta real. Dot prepara o corrige compras a pedido de Erick mediante la entrada compacta de `/prestamos`. El permiso privado `purchase_permissions` es independiente y revocable. Solo Erick decide en «Propuestas de Dot» sobre la versión exacta. El servidor recalcula y usa `reminder_manage_setup` bajo el bloqueo del propietario. La consulta posterior distingue compra vigente, modificada y eliminada. El chat no aporta una prueba verificable de aprobación a Supabase. Guía en `supabase/tests/recordatorios-dot/README.md`.
- `supabase/recordatorios_dot_directos.sql` se aplicó en Supabase y Vercel confirmó el despliegue desde `main` (commit `9b217e7`). Dot consulta las tarjetas de compras abiertas y propone un pago directo con referencia única por propietario y tarjeta. En «Propuestas de Dot», Erick revisa las cuotas y coincidencias y aprueba o rechaza. Si cambia el reparto, se exige revisar la nueva versión. La aprobación reutiliza la RPC manual con el ID de propuesta como clave. Erick confirmó que los aportes históricos de Galvanissa se conservan tal como están.
- `supabase/recordatorios_dot_directos_multiple.sql` se aplicó en Supabase y Vercel confirmó el despliegue desde `main` (commit `db29036`). Dot puede repartir una transferencia a la misma tarjeta entre varias compras con una referencia y una aprobación. El servidor valida la suma y cada saldo, conserva la compatibilidad con una compra y registra una operación por propuesta y un aporte por caso y responsable. El reparto por cuotas y la cobertura de TC se confirman en la misma transacción. Prueba en `supabase/tests/validate_recordatorios_migration.sh --dot-directos`.
- `supabase/recordatorios_redondeo.sql` se aplicó en Supabase y Vercel confirmó el despliegue desde `main` (commit `28e2131`). En pagos directos de tasa cero, el propietario puede marcar un centavo de diferencia en la primera cuota pendiente sin coberturas previas. El pago real cubre esa cuota y la última pendiente absorbe el ajuste inverso, sin cambiar el total ni las fechas. El ajuste se conserva en la operación financiera y se refleja en los saldos y el calendario. En Dot se revisa la misma propuesta y se aprueba su nueva versión. Una diferencia mayor, la última cuota o un saldo incompatible requieren revisión. El pago ordinario conserva su tratamiento parcial.
- `supabase/recordatorios_dot_reabrir_directos.sql` está preparado para publicación. Solo el propietario puede reabrir desde «Propuestas de Dot» un pago directo rechazado sin operación financiera. Conserva ID y referencia, archiva el rechazo y recalcula cuotas y coincidencias en una nueva revisión pendiente. El redondeo se marca de nuevo antes de la aprobación. El reenvío de Dot conserva el estado actual.
- Guía operativa en `supabase/release/README.md`: conciliación preliminar en SQL Editor mediante `recordatorios_conciliacion_lectura.sql`, sin respaldo ni exportación de producción por decisión de Erick. `recordatorios_persistencia_selectiva.sql` calcula y persiste solo casos aptos dentro de una transacción bajo pausa, sin exportación, conservando las fuentes y excluyendo casos ambiguos o fondos aún sin destinar. La reconstrucción selectiva se aplicó en producción y se verificó mediante `recordatorios_verificar_selectiva.sql`.


Los cinco archivos habilitan RLS y definen políticas para usuarios autenticados. Dinero Tanque, Spotify Familiar, Recordatorios y Préstamos aplican aislamiento por `owner_id`. Pretty Salon combina propiedad con membresía compartida por correo para lectura, actualización y eliminación; su tabla de miembros solo permite a cada usuario leer su propia fila. Cronograma también escribe `owner_id` desde el código, pero su esquema y sus políticas no están documentados por un SQL del repositorio.

## Decisiones vigentes

- Portal modular con dominios y rutas independientes, sin navegación global invasiva.
- Páginas de módulo delgadas; hooks para orquestación; services para consultas de tablas; UI separada del acceso a datos.
- Registro de módulos centralizado en `config/modules.ts` y dependencias cruzadas mínimas.
- Compatibilidad prioritaria con Supabase Free y Vercel Hobby/Free.
- Cronograma administra una única lista vigente de materias: no conserva ciclos; sus eliminaciones y limpieza también descartan las actividades relacionadas.
- Pretty Salon conserva una identidad visual y navegación interna propias.
- Recordatorios conserva el historial de cosas devueltas separado y permite reclasificar `No lo sé`; las compras compartidas normales conservan su flujo previo y tasa cero funciona como una opción adicional con distribución y calendario propios.

## Estado operativo conocido

- Compras compartidas: Vercel confirmó el despliegue desde `main` (commit `1e25cf6`) tras la migración de oportunidades. Erick confirmó las comprobaciones manuales del formulario y los saldos en producción.
- Recordatorios: versión manual publicada en Vercel desde `main` (commit `1b54724`). Erick confirmó que el panel aparece, los saldos anteriores se conservan y ejecutó `05-reanudar.sql`. La verificación SQL mostró 8 casos, 1 reconstruido (18 aplicaciones históricas y 18 coberturas TC), 7 casos en flujo heredado, cero diferencias comparables y cero recepciones nuevas; la auditoría anterior carece de huella de fuentes independiente. Erick confirmó el primer circuito real: recepción individual, asignación a cuota, consulta del historial, abono efectivo a TC desde la asignación y reflejo en el caso. Erick decidió conservar los siete casos en el flujo heredado y cerrar la tarea de conciliación. La integración con Dot para Recordatorios está publicada desde `main` (commit `cbd74d2`); Erick confirmó la migración, el hook, los saldos, la lista vacía de propuestas y la habilitación de la cuenta restringida. Erick verificó en producción el circuito completo desde Gmail hasta la aprobación conjunta y los saldos de Spotify y Recordatorios. Dot superó el login HTTPS y la recuperación de sesión entre ejecuciones independientes. Erick confirmó la prueba funcional conjunta: $60 repartidos en $25 y $35 entre dos compras, aprobados desde el portal, con $25 y $45 pendientes respectivamente. No se confirmó por separado el saldo de tarjeta en ese ensayo. El SQL `supabase/recordatorios_dot.sql` y la guía `supabase/tests/recordatorios-dot/README.md` preparan el rol restringido, consultas de obligaciones, propuestas con referencia bancaria y revisión exclusiva del propietario. La aprobación reutiliza la confirmación transaccional manual. La guía de la integración incluye el procedimiento de publicación, vinculación de cuenta, verificación y suspensión. Gmail permanece bajo control de Dot. El cuadre quincenal continúa en uso.
- El cuadre de Pretty Salon tuvo pruebas de uso y correcciones de reversión, pagos exactos y salario dividido; en la conversación aún no quedó confirmada una prueba completa posterior a la última corrección con datos reales.

## Guía de lectura selectiva

- Cronograma: `app/cronograma/`, `features/cronograma/` y `lib/week.ts`; revisar `config/modules.ts` solo si cambia el registro. No existe SQL local del dominio.
- Dinero Tanque: `app/dinero-tanque/`, `features/dinero-tanque/`, `lib/dineroTanque.ts` y `supabase/dinero_tanque.sql`; sumar `config/modules.ts` solo para cambios de registro.
- Spotify Familiar: `app/spotify-familiar/`, `features/spotify-familiar/` y `supabase/spotify_family.sql`; sumar `config/modules.ts` solo para cambios de registro.
- Pretty Salon: `app/pretty-escritorio/`, `features/pretty-salon/`, `supabase/pretty_salon.sql` y, para acceso, `lib/moduleAccess.ts`; sumar `config/modules.ts` solo para cambios de registro.
- Recordatorios: `app/prestamos/`, `features/recordatorios/`, `features/prestamos/`, `supabase/recordatorios_compras.sql` y `supabase/personal_loans.sql`; sumar `config/modules.ts` para cambios de registro.
- Login, selector o shells: `app/login/`, `app/modulos/`, `components/layout/`, `components/ui/`, `lib/supabaseClient.ts`, `lib/moduleAccess.ts` y `config/modules.ts` según el cambio.
