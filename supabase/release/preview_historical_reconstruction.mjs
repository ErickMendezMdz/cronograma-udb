// Utilidad offline. Lee una fotografía exportada de una copia autorizada; no tiene conexión a bases.
import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { register } from "node:module";

register("../../features/recordatorios/tests/typescript-loader.mjs", import.meta.url);
const { loadReminderData } = await import("../../features/recordatorios/services/remindersService.ts");
const { previewHistoricalReconstruction, summarizeHistoricalApplications } = await import("../../features/recordatorios/historicalReconstruction.ts");
const { getParticipantBalances, caseTotals } = await import("../../features/recordatorios/utils.ts");
const { getPersonBalances } = await import("../../features/recordatorios/personBalances.ts");

const [snapshotPath, evidencePath, reportPath, planPath] = process.argv.slice(2);
assert.ok(snapshotPath && evidencePath && reportPath, "Uso: node preview_historical_reconstruction.mjs fotografia.json evidencia.json informe.json [plan.sql]");
const { sourceHash, data } = JSON.parse(readFileSync(snapshotPath, "utf8"));
assert.match(sourceHash, /^[a-f0-9]{64}$/);
const evidence = JSON.parse(readFileSync(evidencePath, "utf8"));
const globalIssues = [];
const cents = (n) => Math.round(Number(n) * 100);
const sum = (rows, field) => rows.reduce((total, row) => total + Number(row[field]), 0);

for (const [key, count] of Object.entries(data.newFinancialCounts)) {
  if (key !== "legacyOperations" && Number(count) !== 0) globalIssues.push(`Ya existen movimientos nuevos: ${key}=${count}; la reconstrucción inicial requiere revisión separada.`);
}
const casesById = new Map(data.reminder_shared_cases.map((r) => [r.id, r]));
const owners = [...new Set(data.reminder_shared_cases.map((r) => r.owner_id))].sort();
const people = new Map(data.reminder_case_participants.map((r) => [r.id, r]));
const purchases = new Map(data.reminder_shared_purchases.map((r) => [r.id, r]));
const payments = new Map(data.reminder_shared_payments.map((r) => [r.id, r]));
const accounts = new Map(data.reminder_savings_accounts.map((r) => [r.id, r]));
const cards = new Map(data.reminder_credit_cards.map((r) => [r.id, r]));
const belongs = (map, id, owner) => id == null || map.get(id)?.owner_id === owner;
for (const row of [...people.values(), ...purchases.values(), ...payments.values(), ...data.reminder_fund_allocations]) {
  if (casesById.get(row.case_id)?.owner_id !== row.owner_id) globalIssues.push(`Caso o propietario incompatible en fuente ${row.id}.`);
}
for (const row of purchases.values()) {
  if (!belongs(cards, row.card_id, row.owner_id)) globalIssues.push(`Tarjeta incompatible en compra ${row.id}.`);
}
for (const row of data.reminder_purchase_shares) {
  const purchase = purchases.get(row.purchase_id), person = people.get(row.participant_id);
  if (!purchase || !person || purchase.owner_id !== row.owner_id || person.owner_id !== row.owner_id || purchase.case_id !== person.case_id) {
    globalIssues.push(`Responsabilidad incompatible ${row.id}.`);
  }
}
for (const row of payments.values()) {
  if (people.get(row.participant_id)?.case_id !== row.case_id || people.get(row.participant_id)?.owner_id !== row.owner_id ||
      !belongs(cards, row.card_id, row.owner_id) || !belongs(accounts, row.account_id, row.owner_id) || row.operation_id || row.receipt_id) {
    globalIssues.push(`Aporte incompatible o gestionado ${row.id}.`);
  }
}
for (const row of data.reminder_fund_allocations) {
  if (payments.get(row.payment_id)?.case_id !== row.case_id || payments.get(row.payment_id)?.owner_id !== row.owner_id ||
      !belongs(cards, row.card_id, row.owner_id) || !belongs(accounts, row.account_id, row.owner_id) || row.operation_id || row.source_type !== "legacy") {
    globalIssues.push(`Destino incompatible o gestionado ${row.id}.`);
  }
}

// Carga los mismos modelos que usa el portal anterior, sin el saldo explícito nuevo.
function snapshotClient() {
  return { from(table) {
    let rows = [...data[table]];
    const query = {
      select() { return query; },
      eq(key, value) { rows = rows.filter((row) => row[key] === value); return query; },
      order(key, options = {}) {
        const direction = options.ascending === false ? -1 : 1;
        rows.sort((a,b) => direction * (typeof a[key] === "number" ? a[key]-b[key] : String(a[key]).localeCompare(String(b[key]))));
        return query;
      },
      then(resolve, reject) { return Promise.resolve({data:rows,error:null}).then(resolve,reject); },
    };
    return query;
  }};
}
const reports = [], ownerReports = [], operations = [];
for (const ownerId of owners) {
  const { data: loaded, error } = await loadReminderData(snapshotClient(), ownerId, false);
  if (error) throw error;
  const ownerPlans = [];
  for (const sharedCase of loaded.cases) {
    const observed = evidence[sharedCase.id];
    const issues = [];
    let verified = false;
    if (observed?.purchaseIds) {
      const original = sharedCase.purchases.map((p) => p.id).sort();
      const provided = [...observed.purchaseIds].sort();
      if (JSON.stringify(original) === JSON.stringify(provided) && typeof observed.evidence === "string" && observed.evidence.trim()) {
        const indexed = new Map(sharedCase.purchases.map((p) => [p.id,p]));
        const ordered = observed.purchaseIds.map((id) => indexed.get(id));
        if (ordered.every((p,i) => i===0 || ordered[i-1].purchaseDate >= p.purchaseDate)) {
          sharedCase.purchases = ordered;
          verified = true;
        }
      }
      if (!verified) issues.push("El orden aportado no coincide con la compra vigente o falta evidencia.");
    }
    for (const purchase of sharedCase.purchases) {
      for (const person of sharedCase.participants) {
        const share = purchase.shares.find((s) => s.participantId === person.id);
        if (!share || (sharedCase.caseType === "shared" && cents(share.amount) !== Math.ceil(cents(purchase.amount)/sharedCase.participants.length))) {
          issues.push(`Responsabilidad faltante o distinta del reparto vigente: ${purchase.id}/${person.id}.`);
        }
      }
      if (sharedCase.caseType === "installment" && purchase.shares.reduce((n,s)=>n+cents(s.amount),0)!==cents(purchase.amount)) {
        issues.push(`Las responsabilidades de compra ${purchase.id} no suman el importe original.`);
      }
    }
    if (!sharedCase.participants.length && sharedCase.purchases.length) issues.push("Compra sin responsables.");
    const plan = previewHistoricalReconstruction(sharedCase,verified);
    const proposed = summarizeHistoricalApplications(plan.targets,plan.applications,plan.cardApplications);
    const balances = getParticipantBalances(sharedCase).map((balance) => {
      const rows = proposed.filter((r) => r.participantId===balance.id);
      const actual = sum(rows,"pendingCents");
      if (actual!==cents(balance.pending)) issues.push(`Saldo por persona distinto: ${balance.id}, diferencia ${actual-cents(balance.pending)} centavos.`);
      return {participantId:balance.id,name:balance.name,assignedCents:cents(balance.assigned),receivedCents:cents(balance.paid),
        pendingBeforeCents:cents(balance.pending),pendingAfterCents:actual};
    });
    const totals = caseTotals(sharedCase);
    if (sum(plan.credits,"fundsPendingCents")!==cents(totals.unallocated)) issues.push("Los fondos pendientes no coinciden con el portal.");
    if (sum(plan.cardApplications,"amountCents")+sum(plan.cardExcess,"excessCents")!==cents(totals.cardPaid)) issues.push("Los abonos a TC no coinciden con el portal.");
    if (plan.credits.some((c)=>c.creditPendingCents>0)) issues.push("Crédito histórico excedente por participante: la RPC actual exige conciliarlo antes de nuevas aplicaciones.");
    if (plan.cardExcess.some((c)=>c.excessCents>0)) issues.push("Cobertura TC excedente o sin tarjeta identificada: requiere conciliación.");
    if (sharedCase.caseType==="shared" && plan.cardApplications.length && !observed?.sharedCardInferenceAccepted) issues.push("La atribución TC por compra compartida es inferida; falta constancia de revisión.");
    if (observed?.sharedCardInferenceAccepted && !(typeof observed.evidence==="string" && observed.evidence.trim())) issues.push("Falta evidencia de revisión de la atribución compartida.");
    const blockers = [...plan.issues.filter((x)=>x.blocking).map((x)=>x.detail), ...issues];
    const report = {ownerId,caseId:sharedCase.id,title:sharedCase.title,status:sharedCase.status,
      purchaseOrder:sharedCase.purchases.map((p)=>p.id),orderVerified:verified,balances,totals,
      reference:plan.reference,proposed,differences:plan.differences,credits:plan.credits,cardExcess:plan.cardExcess,
      observations:plan.issues.filter((x)=>!x.blocking).map((x)=>x.detail),blockers};
    reports.push(report);
    ownerPlans.push({report,plan});
  }
  ownerReports.push({ownerId,people:getPersonBalances(loaded.cases)});
  const applications=ownerPlans.flatMap(({plan})=>plan.applications);
  const cardApplications=ownerPlans.flatMap(({plan})=>plan.cardApplications);
  const audit=ownerPlans.map(({report})=>({caseId:report.caseId,purchaseOrder:report.purchaseOrder,credits:report.credits,
    cardExcess:report.cardExcess,issues:report.observations,sourceOrder:"fecha ascendente e ID; atribución histórica reconstruida"}));
  const hash=createHash("sha256").update(JSON.stringify({applications,cardApplications,audit})).digest("hex");
  if (ownerPlans.length) operations.push({ownerId,operationId:randomUUID(),applications,cardApplications,audit,hash});
}
const ready=globalIssues.length===0 && reports.every((r)=>r.blockers.length===0 && r.differences.length===0);
const report={sourceHash,ready,globalIssues,cases:reports,peopleBefore:ownerReports,
  operationRefs:operations.map(({ownerId,operationId,hash})=>({ownerId,operationId,hash})),
  plannedRows:{operations:operations.length,applications:operations.reduce((n,o)=>n+o.applications.length,0),cardApplications:operations.reduce((n,o)=>n+o.cardApplications.length,0)}};
writeFileSync(reportPath,JSON.stringify(report,null,2)+"\n",{mode:0o600,flag:"wx"});
if (ready && planPath) {
  const payload=JSON.stringify({sourceHash,ready,operations}).replaceAll("'","''");
  writeFileSync(planPath,`insert into reconstruction_plan(data) values ('${payload}'::jsonb);\n`,{mode:0o600,flag:"wx"});
}
console.log(JSON.stringify({ready,cases:reports.length,blocked:reports.filter((r)=>r.blockers.length||r.differences.length).length,globalIssues:globalIssues.length,plannedRows:report.plannedRows,planGenerated:Boolean(ready&&planPath)}));
if (!ready) process.exitCode=2;
