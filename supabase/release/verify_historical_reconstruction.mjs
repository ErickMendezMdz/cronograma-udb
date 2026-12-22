// Comparación offline de la fotografía revisada y las filas persistidas, antes de reanudar escrituras.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { register } from "node:module";
register("../../features/recordatorios/tests/typescript-loader.mjs",import.meta.url);
const { summarizeHistoricalApplications, compareHistoricalCoverage } = await import("../../features/recordatorios/historicalReconstruction.ts");
const [sourcePath, reportPath, persistedPath] = process.argv.slice(2);
assert.ok(sourcePath && reportPath && persistedPath,"Uso: node verify_historical_reconstruction.mjs fotografia.json informe.json verificacion.json");
const [source,report,persisted] = [sourcePath,reportPath,persistedPath].map((p)=>JSON.parse(readFileSync(p,"utf8")));
assert.equal(report.ready,true);
assert.equal(source.sourceHash,report.sourceHash);
const {newFinancialCounts: beforeCounts,...before} = source.data;
const {newFinancialCounts: afterCounts,...after} = persisted.snapshot.data;
assert.deepEqual(after,before,"Las fuentes originales deben conservarse");
assert.equal(afterCounts.receipts,beforeCounts.receipts);
assert.equal(afterCounts.legacyOperations,beforeCounts.legacyOperations);
assert.equal(afterCounts.applications,report.plannedRows.applications);
assert.equal(afterCounts.cardApplications,report.plannedRows.cardApplications);
assert.equal(afterCounts.operations,report.plannedRows.operations);
const applications = persisted.applications.map((row)=>({
  caseId:row.case_id,purchaseId:row.purchase_id,participantId:row.participant_id,installmentNumber:row.installment_number,
  paymentId:row.payment_id,amountCents:Math.round(Number(row.amount)*100),origin:row.origin,
}));
const cardApplications=persisted.cardApplications.map((row)=>({
  caseId:row.case_id,purchaseId:row.purchase_id,participantId:row.participant_id,installmentNumber:row.installment_number,
  paymentId:row.payment_id,fundAllocationId:row.fund_allocation_id,cardId:row.card_id,amountCents:Math.round(Number(row.amount)*100),
  origin:row.origin,sourceType:row.source_type,
}));
assert.ok(applications.every((a)=>a.origin==="historical_reconstructed"));
assert.ok(cardApplications.every((a)=>a.origin==="historical_reconstructed"&&a.sourceType==="legacy"));
assert.equal(persisted.operations.length,report.plannedRows.operations);
const byOperation = new Map(persisted.operations.map((o)=>[`${o.owner_id}/${o.id}`,o.request_hash]));
for (const operation of report.operationRefs) {
  assert.equal(byOperation.get(`${operation.ownerId}/${operation.operationId}`),operation.hash,"Clave o huella de reconstrucción distinta");
}
const differences=[];
for (const c of report.cases) {
 const actual=summarizeHistoricalApplications(c.reference,applications.filter(a=>a.caseId===c.caseId),cardApplications.filter(a=>a.caseId===c.caseId));
 // Referencia conserva las comparaciones históricamente verificables; propuesta incluye también la inferencia TC compartida revisada.
 differences.push(...compareHistoricalCoverage(c.reference,actual),...compareHistoricalCoverage(c.proposed,actual));
 for (const person of c.balances) {
  assert.equal(actual.filter(r=>r.participantId===person.participantId).reduce((n,r)=>n+r.pendingCents,0),person.pendingBeforeCents);
 }
}
assert.deepEqual(differences,[],"Diferencias por compra, cuota y participante");
console.log(JSON.stringify({cases:report.cases.length,obligations:report.cases.reduce((n,c)=>n+c.reference.length,0),differences:0,originalSourcesPreserved:true}));
