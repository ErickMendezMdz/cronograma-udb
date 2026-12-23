# Publicación coordinada de aportes distribuidos (versión manual)

Rama `feature/recordatorios-aportes-distribuidos`. Procedimiento de publicación sujeto a una autorización posterior de Erick. La revisión de solo lectura se realizará sin respaldo ni restauración de producción. El ensayo anterior con Auth, PostgREST y Chromium está documentado en [la guía de pruebas](../tests/README.md).

## 1. Preparación y revisión del espacio

- Identificar el proyecto Supabase, el despliegue Vercel vigente y la revisión exacta del código y SQL. Conservar el ID del despliegue anterior y la configuración de entorno aplicable sin copiar claves al repositorio. Revisar el diff y ejecutar `npm run test:recordatorios`, `npm run lint`, `npm run build` y `git diff --check`.
- Erick decidió prescindir del respaldo y la restauración de producción. La conciliación preliminar se realiza directamente en el SQL Editor mediante una sola consulta de lectura del módulo. No se exportan tablas ni se copian datos a otro entorno. El ensayo de PostgreSQL con datos ficticios sigue siendo reproducible.
- Antes de la ventana, revisar Usage de Supabase para todo el proyecto y el período vigente: tamaño de base incluyendo índices, egress ordinario y cacheado, almacenamiento, MAU y crecimiento esperado. Free incluye 500 MB de base, 5 GB de transferencia no cacheada, 5 GB cacheada, 1 GB de archivos y 50.000 MAU. [Precios de Supabase](https://supabase.com/pricing). En el ensayo anterior de navegador, las doce tablas de Recordatorios ocuparon 942.080 bytes físicos; es una muestra pequeña.
- En Vercel verificar Usage del proyecto y de la cuenta Hobby, el período de medición, transferencia rápida (100 GB), transferencia de origen (10 GB), CDN requests, uso de Functions/CPU/memoria y capacidad de compilar y promover. Confirmar que el consumo actual más la proyección y margen para el ensayo/rollback caben en las cuotas. [Hobby](https://vercel.com/docs/plans/hobby) · [Manage and optimize usage](https://vercel.com/docs/pricing/manage-and-optimize-usage). Si no hay espacio o margen suficiente, detener la publicación.

## 2. Orden exacto de instalación y comprobaciones

Aplicar como propietario/migrador de la base aislada primero. En la ventana futura aplicar esta misma secuencia con detenerse ante cualquier error. Los SQL del repo son archivos completos; no repetir los SQL base después del cierre de permisos porque redefinen las políticas. `personal_loans.sql` es independiente: comprobar que existe `public.personal_loans` (la vista inicial de /prestamos), aplicar solo si falta.

| Orden | Archivo en `supabase/` | Dependencia y comprobación |
|---:|---|---|
| 1 | `recordatorios_compras.sql` | Esquema legado y RLS. Comprobar ocho tablas `reminder_*` heredadas y conteos/importe original. |
| 2 | `recordatorios_aportes_distribuidos.sql` | 1. Comprobar cuatro tablas nuevas, FKs, columnas de vínculo y lectura propia. Los registros antiguos deben conservarse. |
| 3 | `recordatorios_crear_aporte.sql` | 2. Alta tradicional y `reminder_lock_owner`; reintento con misma clave sin duplicar. |
| 4 | `recordatorios_editar_eliminar_aporte.sql` | 3. Edición/eliminación; verificar límites de destinos y protección de historial. |
| 5 | `recordatorios_destinos_fondos.sql` | 4. Alta, edición y eliminación de destinos; verificar saldo disponible. |
| 6 | `recordatorios_recepciones.sql` | 5. Previa/confirmación inicial; comprobar remanente y clave. |
| 7 | `recordatorios_distribuciones.sql` | 6. Reparto posterior; verificar saldo vigente y revisión si cambia. |
| 8 | `recordatorios_abonos_reversiones.sql` | 7. Abono real, adelanto, pago directo y reversión. Probar recuperación y protección de cuota posterior. |
| 9 | `recordatorios_lecturas_financieras.sql` | 8. Consultar resumen, recepciones y ambos historiales; contrastar saldos. |
| 10 | `recordatorios_transicion.sql` | 9. RPC de compras/casos/catálogos y retiro de permisos de escritura de las ocho tablas antiguas. Confirmar rechazo de cliente anterior. |

Estas comprobaciones que generan movimientos se hacen en la instancia ficticia. En la futura ventana, antes de habilitar las escrituras, consultar existencia de tablas/RPC/permiso/RLS, por ejemplo `to_regclass('public.reminder_obligation_applications')`, `to_regprocedure('public.reminder_financial_snapshot(uuid)')`, `pg_class.relrowsecurity` y las verificaciones siguientes. Con `psql -X -v ON_ERROR_STOP=1 -f archivo.sql` se detiene el script que falla; registrar cada archivo aplicado. Si el proceso se interrumpe, la base puede quedar entre migraciones: inspeccionar resultados y completar/corregir antes de continuar. No usar `supabase db push` automático para estos archivos fuera de migrations.

## 3. Conciliación histórica sin escrituras ni exportación

1. Abrir Supabase → proyecto correcto → SQL Editor → New query.
2. Copiar íntegramente el contenido de [recordatorios_conciliacion_lectura.sql](recordatorios_conciliacion_lectura.sql) y ejecutar Run. La consulta es una sola sentencia `WITH ... SELECT`, usa el esquema legado y una única fotografía MVCC. No crea objetos ni modifica datos. No necesita las migraciones nuevas. Incluye los casos abiertos y cerrados de Compras con tarjeta de crédito.
3. Compartir únicamente las filas `resumen`, `pendiente` y `diferencia_cuota` de la cuadrícula. El resumen cuenta casos y obligaciones (compra, participante, cuota), compara importes en centavos y separa dinero recibido, cobertura, pendiente, abonos TC y fondos sin destinar. Los detalles incluyen identificadores internos y la razón de revisión; no se requieren nombres, bancos, notas, contraseñas ni exportaciones. Si falla, compartir el mensaje de error sin datos sensibles.
4. Interpretar `matching_verified` como obligaciones que coinciden **en el cálculo reproducible** y no tienen ambigüedad detectada de su caso; `different` cuenta obligaciones con diferencia numérica; `pending_review` cuenta las restantes con ambigüedad (las tres categorías son disjuntas). El cálculo anterior consume totales acumulados; la propuesta simula atribución FIFO por fuente con intersecciones de intervalos. No prueba qué depósito histórico financió una obligación. Los pagos compartidos solo tienen referencia histórica agregada por persona/tarjeta; su detalle por compra es inferido. Los empates muestran un orden reproducible de fecha de compra descendente e ID, y requieren confirmar la entrada histórica. La consulta marca casos que requieren revisión aunque sus importes coincidan.
5. Resolver con Erick toda diferencia de centavos, referencia incompatible, responsabilidad faltante, crédito excedente, destino sobredestinado, abono TC sin tarjeta, pago directo sin destino coincidente y ambigüedad de orden/atribución. Los resultados que no se puedan comprobar quedan pendientes. La consulta marca también si detecta el esquema financiero nuevo, pues en ese caso la revisión del flujo legado no es suficiente. La separación entre crédito para deuda futura y fondos sin destinar debe mantenerse.

La persistencia selectiva usa [recordatorios_persistencia_selectiva.sql](recordatorios_persistencia_selectiva.sql), con el mismo cálculo de lectura y una transacción bajo bloqueo. Decide sobre los datos vigentes, sin exportarlos. Excluye todos los casos con diferencias o ambigüedad, referencias incompatibles, crédito o abonos TC excedentes, fondos sobredestinados y fuentes nuevas o previas incompatibles. También excluye aportes históricos con fondos sin destinar: reconstruirlos hoy los protegería contra la operación tradicional de destino y el abono manual solo acepta aplicaciones confirmadas. El informe preliminar puede haber contado esos casos como coincidentes; por esto no se presupone que exactamente dos de los ocho casos reales sean aptos.

Los casos pendientes sin historial explícito mantienen los aportes originales y las lecturas y RPC tradicionales. Si sus propios datos tienen referencias incompatibles, las RPC rechazan esas referencias, incluso sin reconstrucción; deben corregirse antes de la operación afectada. La protección distribuida continúa por participante/caso. Un participante sin fuentes históricas puede usar una recepción nueva si sus referencias son válidas; no existe un interruptor permanente de modo heredado por caso. Si se quiere impedir cualquier cambio voluntario de modo en todos los responsables de un caso pendiente, queda pendiente una regla específica por caso. Los casos aptos con fuentes generan una operación histórica por caso, cada aplicación de participante y cada cobertura TC contra su fuente original. Los casos sin movimientos no generan operaciones. Una reejecución con los mismos datos devuelve `ya_reconstruido`; si cambiaron las fuentes o aparecieron aplicaciones nuevas, devuelve pendiente de conciliación, sin volver a persistir. El script exige los permisos pausados y comprueba fuente íntegra, cobertura por cuota y montos por fuente antes del commit; cualquier fallo revierte todo el lote.

## 4. Ventana de publicación (solo cuando se autorice)

1. Coordinar el cierre con Erick y los escritores privilegiados. Preparar el frontend exacto y conservar el ID del despliegue anterior. Mantener las operaciones vigentes hasta la ventana acordada.
2. **Cerrar y verificar las escrituras antes de la conciliación definitiva**, mediante `recordatorios_cerrar_escrituras.sql` y `recordatorios_verificar_pausa.sql`. Registrar los permisos originales de Recordatorios, confirmar solicitudes en curso drenadas, pausar escritores privilegiados y registrar la hora UTC. Esta fase futura requiere autorización expresa. No generar respaldo.
3. Repetir `recordatorios_conciliacion_lectura.sql` sobre el esquema legado congelado. Comparar con el resumen preliminar y evidencia aprobada. Si cambió la fotografía, revisar los resultados vigentes. Los casos pendientes pueden quedar intactos cuando conservan las operaciones heredadas; si presentan referencias incompatibles que impiden esas operaciones o historial previamente gestionado, requiere decisión de Erick antes de activar.
4. Instalar los diez SQL en una sola transacción con `preparar_migracion_pausada.sh` y verificar nuevamente los permisos. Las concesiones intermedias no se hacen visibles a otros clientes. La pestaña antigua debe recibir SQLSTATE 42501/HTTP 403 al escribir directamente incluso después de reanudar RPC. Si falla la instalación, la transacción se revierte.
5. En el SQL Editor, ejecutar íntegro [recordatorios_persistencia_selectiva.sql](recordatorios_persistencia_selectiva.sql). No requiere `psql` ni archivos de datos. Se ejecuta como una sola sentencia `DO`, con todas las validaciones y escrituras en la misma transacción; el editor puede mostrar éxito sin filas. Ejecutar después, en una consulta nueva, [recordatorios_verificar_selectiva.sql](recordatorios_verificar_selectiva.sql), que devuelve `resumen` y `caso` sin depender de tablas temporales de otra sesión. Comprobar `aptos_sin_reconstruir=0`, `previos_incompatibles=0` y `recepciones=0`, además de: `fuentes_originales_intactas=true` si hay auditorías con huella (puede ser `null` si no se reconstruyó ningún caso o la auditoría es anterior), `diferencias_casos_reconstruidos_centavos=0`, `casos=8` si no cambió el conjunto real, y los conteos de estados que determine el SQL. Un pendiente informa su motivo y no recibe filas históricas. Revisar el resultado antes del push. Si no cambió el estado, una segunda ejecución debe devolver cero aplicaciones/coberturas nuevas y los casos ya reconstruidos, sin repetir operaciones. Si aparece error, toda la transacción revierte y se conserva la pausa anterior.
6. Promover el frontend exacto y comprobar sesión, lecturas de casos, saldos por persona e historial. Con aprobación de activación, ejecutar `recordatorios_reanudar_rpc.sql`, conservar revocaciones directas, verificar la caché PostgREST y registrar el corte. El formulario actualizado usa las RPC y las pestañas antiguas deben recargarse.

## 5. Si falla y verificación posterior

**Antes de confirmar movimientos nuevos:** mantener la pausa. Un error durante una transacción de migración o reconstrucción permite rollback de esa transacción. Si ya confirmó, conservar las tablas y las fuentes originales; inspeccionar operaciones y corregir hacia delante. Cualquier reversión de esquema o permisos requiere una operación ensayada que demuestre que no se pierden datos ni aplicaciones. Vercel Hobby permite volver al despliegue inmediatamente anterior, pero esa acción no revierte la base y el frontend anterior puede resultar incompatible. [Instant Rollback de Vercel](https://vercel.com/docs/instant-rollback).

**Después de confirmar movimientos nuevos:** volver a pausar las RPC, drenar solicitudes, verificar las operaciones por sus claves dentro de la base y preservar las filas e historial. Corregir hacia delante y promover una versión compatible. No reabrir escrituras directas. Sin respaldo no existe una copia propia a la cual regresar si se pierden datos o hay corrupción irreversible; tampoco se garantiza un punto de recuperación gestionado. Una recuperación catastrófica requerirá revisar las opciones efectivamente disponibles con Supabase y autorización de Erick. La decisión de publicar debe asumir esta limitación; evitar operaciones destructivas.

**Checklist posterior (sin escrituras inicialmente):**
- [ ] Sesión y consultas por caso, persona y cuota coinciden con el informe conciliado.
- [ ] Historial separa dinero recibido, remanente, recuperaciones y pagos a tarjeta; paginación funciona.
- [ ] Permisos de clientes antiguos rechazados; RPC nuevas habilitadas únicamente a autenticados; revisar aislamiento por propietario.
- [ ] Repetir en entorno ficticio el circuito de $150 de la [guía de pruebas](../tests/README.md), pérdida de respuesta, formulario tradicional y reversión.
- [ ] Revisar tamaño/egress y errores Supabase, Usage/Observability y despliegue Vercel; programar revisiones con Erick después de la primera activación.
- [ ] **Prueba con un único abono real: aprobación individual de Erick antes de registrar.** Mostrar importe, responsable, caso/compra/cuota, origen del dinero y tarjeta si corresponde; anotar saldos anteriores, revisar propuesta, confirmar una sola vez y registrar ID/clave. Recargar y cotejar recepción, asignaciones, pendientes, cobertura TC y remanente. Si falla o la respuesta se pierde, consultar el historial de esa clave y repetir únicamente la misma confirmación; si queda discrepancia, pausar y preservar datos. Ningún movimiento ficticio de prueba en producción.

### Orden para el SQL Editor

En una ventana autorizada, ejecutar los siguientes archivos o salidas SQL completas, cada uno en una nueva consulta. Las dos primeras salidas se generan localmente, sin conectarse a la base:

```bash
bash supabase/release/preparar_migracion_pausada.sh --cierre > /tmp/recordatorios-cierre-editor.sql
bash supabase/release/preparar_migracion_pausada.sh --editor > /tmp/recordatorios-migracion-editor.sql
```

1. `/tmp/recordatorios-cierre-editor.sql` (cierra y verifica permisos).
2. `recordatorios_conciliacion_lectura.sql` (revisión definitiva de solo lectura).
3. `/tmp/recordatorios-migracion-editor.sql` (diez SQL en una transacción, con pausa verificada).
4. `recordatorios_persistencia_selectiva.sql` (reconstrucción selectiva atómica).
5. `recordatorios_verificar_selectiva.sql` (comprobación de solo lectura en una nueva consulta).

El push y la promoción se hacen después de revisar los resultados y el margen de recursos. Mantener la pausa hasta verificar el frontend; la reanudación usa `recordatorios_reanudar_rpc.sql`, sin la línea inicial de psql `\set ON_ERROR_STOP on` en el SQL Editor.

## 6. Ensayo local reproducible

Para la persistencia selectiva, sin respaldo ni restauración:

```bash
bash supabase/release/test_persistencia_selectiva.sh
```

El ensayo crea un clúster local descartable, prepara seis casos ficticios (dos aptos y cuatro pendientes), fuerza un error en el segundo caso apto, comprueba rollback completo, reejecución sin duplicados, saldos por persona/caso/cuota, destino tradicional de fondos y vista previa distribuida que comienza por el saldo parcial. Usa las mismas variables de entorno PostgreSQL indicadas a continuación. Para el ensayo histórico anterior exclusivamente ficticio:

```bash
bash supabase/release/rehearse_publication.sh
```

Requiere PostgreSQL local (`initdb`, `pg_ctl`, `psql`, `pg_dump`, `pg_restore`), Node y las dependencias ya instaladas del repositorio. Acepta `PG_BIN`, `PG_SHARE_DIR` y `PG_LOCAL_LIBRARY_PATH` como el guion anterior. El ensayo crea un clúster descartable de socket Unix, sin TCP, prepara cuatro casos ficticios y aplica todos los SQL. Comprueba la consulta de solo lectura contra el cálculo TypeScript por cuota, pausa, previa sin escrituras con bloqueos, resolución ficticia de excedentes/empates, respaldo/restauración a otra base del clúster, rechazo de huella desactualizada, persistencia y verificación por cuota, reejecución sin duplicados, reanudación y nueva pausa preservando un movimiento confirmado. Destruye solo su clúster temporal al finalizar. No ejecuta este procedimiento contra Supabase remoto.
