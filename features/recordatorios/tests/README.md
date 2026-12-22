# Caracterización financiera de Recordatorios

Ejecutar desde la raíz con `npm run test:recordatorios` (Node.js 20.20.1 en el entorno revisado). Se utiliza `node:test`, TypeScript y el renderizado estático de React, todos disponibles en el proyecto. Los datos son ficticios y las pruebas no realizan consultas de red ni escrituras financieras.

Las pruebas ejecutan `getParticipantBalances`, `caseTotals`, `getPersonBalances`, `getInstallments`, `getInstallmentCoverage` y los componentes reales de detalle. Las pruebas de referencia conservan sus resultados salvo el pendiente global, cuya expectativa se actualizó para comprobar la corrección del defecto. La suite también cubre el aislamiento por tarjeta y responsable, las diferencias de centavos y los casos con y sin excedentes en ambas modalidades.

## Reglas conservadas al centralizar la cobertura

- Tasa cero: el calendario, el resumen mensual, las fechas pendientes de `getParticipantBalances()` y el pendiente actual de la vista por persona consumen `getInstallmentCoverage()`. Los importes por cuota se calculan en centavos; A TC se limita al total nominal de la cuota para mostrarlo, mientras cada responsable conserva su cobertura individual.
- Fechas pendientes: `getParticipantBalances()` conserva el vencimiento por día; la vista por persona cuenta todo el mes actual aunque la cuota venza más adelante.
- Compra compartida: mantiene su responsabilidad equitativa, orden por fecha de compra y dos oportunidades de pago. Su detalle de tarjeta agrupa todos los destinos por participante y tarjeta (incluidas las tarjetas eliminadas). El cálculo por cuota de tasa cero considera únicamente destinos con tarjeta identificada y cubre responsabilidades específicas.
- Los totales generales de aportes, destinos y crédito excedente conservan su cálculo original. El pendiente del caso suma los saldos pendientes individuales en centavos. Los formularios de registro y destino de fondos conservan su comportamiento previo.

## Comportamientos comprobados

- **Desempate entre cuotas:** dos compras de $50 con el mismo vencimiento reciben un aporte de $50 y un abono a TC de $30. La primera compra del arreglo recibe toda la cobertura disponible. Al invertir el arreglo, cambia la compra cubierta. `getInstallments()` ordena únicamente por vencimiento; `loadReminderData()` obtiene las compras ordenadas por fecha de compra descendente, sin un criterio adicional para fechas de compra iguales. La prueba fija ambos órdenes para que la futura reconstrucción histórica tenga en cuenta esta dependencia.
- **Pendiente global corregido:** Ana debe $60 y aporta $100, mientras Luis debe $40 y no aporta. Antes `caseTotals().pending` devolvía $0; ahora devuelve $40 y coincide con el saldo de Luis. En una compra compartida de $100 entre ambos, Ana aporta $100 y el pendiente global pasa de $0 a $50. En los dos casos, con $30 abonados a TC, se conservan $100 recibidos y $70 sin destinar. Las pruebas también comprueban que un excedente de Ana no cubre otro caso y que, sin excedentes, el pendiente total y el exigible del mes mantienen sus reglas respectivas.
- **Excedentes independientes:** un aporte de $100, obligaciones por $60 y abonos a TC por $80 deja $40 de crédito para cubrir obligaciones y $20 de fondos sin destinar. Al añadir una obligación de $30 de la misma tarjeta y participante, se aprovechan $30 de crédito y $20 de cobertura previa a TC; quedan $10 de crédito y $20 sin destinar, con los importes originales recibido y abonado intactos.

Estas pruebas describen el comportamiento vigente, incluidos los resultados que deberán cambiar al introducir aplicaciones explícitas. El desempate por fecha y la aplicación histórica de excedentes siguen pendientes de los bloques posteriores.
