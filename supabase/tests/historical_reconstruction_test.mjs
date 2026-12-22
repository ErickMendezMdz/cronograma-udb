import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { execFileSync } from "node:child_process";
import { register } from "node:module";
import { fileURLToPath } from "node:url";

register("../../features/recordatorios/tests/typescript-loader.mjs", import.meta.url);
const { previewHistoricalReconstruction, compareHistoricalCoverage, summarizeHistoricalApplications } = await import("../../features/recordatorios/historicalReconstruction.ts");
const { loadReminderData } = await import("../../features/recordatorios/services/remindersService.ts");
const { caseTotals, getParticipantBalances } = await import("../../features/recordatorios/utils.ts");

const [psqlPath, socket, port, dataDir] = process.argv.slice(2);
assert.match(socket, /^\/tmp\/recordatorios-db\.[^/]+\/socket$/);
assert.equal(dataDir, socket.replace(/\/socket$/, "/data"));
assert.equal(port, "55432");
const args = ["-X", "-q", "-At", "-h", socket, "-p", port, "-U", "fixture_admin", "-d", "recordatorios_validation", "-v", "ON_ERROR_STOP=1"];
const env = { PATH: "/usr/bin:/bin", HOME: dataDir, LC_ALL: "C", LD_LIBRARY_PATH: process.env.PG_LOCAL_LIBRARY_PATH ?? "" };
function sql(query) {
  return execFileSync(psqlPath, [...args, "-c", query], { env, encoding: "utf8", maxBuffer: 8 * 1024 * 1024 }).trim();
}

assert.equal(sql("select current_database() || '|' || current_user || '|' || current_setting('data_directory') || '|' || (inet_server_addr() is null)::text || '|' || (current_setting('listen_addresses') = '')::text"),
  `recordatorios_validation|fixture_admin|${dataDir}|true|true`);

const id = (number) => `00000000-0000-4000-8000-${String(number).padStart(12, "0")}`;
const fixtureCases = [1001, 1002, 1003, 1004].map(id);
const tables = ["reminder_credit_cards", "reminder_savings_accounts", "reminder_shared_cases", "reminder_case_participants", "reminder_shared_purchases", "reminder_purchase_shares", "reminder_shared_payments", "reminder_fund_allocations"];
const caseFilter = "select id from fixture.historical_cases";

function snapshot() {
  const filters = {
    reminder_credit_cards: "true", reminder_savings_accounts: "true",
    reminder_shared_cases: `t.id in (${caseFilter})`,
    reminder_case_participants: `t.case_id in (${caseFilter})`,
    reminder_shared_purchases: `t.case_id in (${caseFilter})`,
    reminder_purchase_shares: `t.purchase_id in (select id from public.reminder_shared_purchases where case_id in (${caseFilter}))`,
    reminder_shared_payments: `t.case_id in (${caseFilter})`, reminder_fund_allocations: `t.case_id in (${caseFilter})`,
  };
  const expressions = tables.map((table) => {
    const order = table === "reminder_shared_purchases" ? "(select position from fixture.historical_purchase_order where purchase_id = t.id), t.id" : "t.id";
    return `'${table}', (select coalesce(jsonb_agg(to_jsonb(t) order by ${order}), '[]'::jsonb) from public.${table} t where ${filters[table]})`;
  });
  return JSON.parse(sql(`select jsonb_build_object(${expressions.join(", ")})`));
}

// El mismo ensamblador del portal recibe las filas SQL en el orden registrado por la fixture.
// El adaptador solo emula la consulta en memoria, sin acceder al cliente Supabase real.
function snapshotClient(rows) {
  return {
    from(table) {
      let data = [...rows[table]];
      const query = {
        select() { return query; },
        eq(column, value) { data = data.filter((row) => row[column] === value); return query; },
        order(column, options = {}) {
          const direction = options.ascending === false ? -1 : 1;
          data.sort((a, b) => direction * (typeof a[column] === "number" ? a[column] - b[column] : String(a[column]).localeCompare(String(b[column]))));
          return query;
        },
        then(resolve, reject) { return Promise.resolve({ data, error: null }).then(resolve, reject); },
      };
      return query;
    },
  };
}

async function loadCases(rows) {
  const result = [];
  for (const ownerId of [id(1), id(2)]) {
    const loaded = await loadReminderData(snapshotClient(rows), ownerId, false);
    assert.equal(loaded.error, null);
    for (const sharedCase of loaded.data.cases) result.push({ ownerId, sharedCase });
  }
  assert.deepEqual(result.map(({ sharedCase }) => sharedCase.id).sort(), [...fixtureCases].sort());
  return result;
}

function existingRows() {
  return JSON.parse(sql(`select jsonb_build_object(
    'applications', (select coalesce(jsonb_agg(to_jsonb(a) order by a.id), '[]') from public.reminder_obligation_applications a where case_id in (${caseFilter})),
    'cardApplications', (select coalesce(jsonb_agg(to_jsonb(a) order by a.id), '[]') from public.reminder_card_applications a where case_id in (${caseFilter})),
    'operations', (select coalesce(jsonb_agg(to_jsonb(o) order by owner_id,id), '[]') from public.reminder_financial_operations o where operation_type='historical_reconstruction'),
    'receipts', (select count(*) from public.reminder_payment_receipts),
    'funds', (select count(*) from public.reminder_fund_allocations))`));
}

function reconstructionStorage() {
  return JSON.parse(sql(`select jsonb_object_agg(name, jsonb_build_object(
    'tableBytes', pg_table_size(('public.' || name)::regclass),
    'indexBytes', pg_indexes_size(('public.' || name)::regclass),
    'totalBytes', pg_total_relation_size(('public.' || name)::regclass)))
    from unnest(array['reminder_financial_operations','reminder_obligation_applications','reminder_card_applications']) as name`));
}

// El nuevo esquema conserva el calendario en compras y responsabilidades. Reconstruirlo
// desde PostgreSQL permite verificar fechas y montos además de las aplicaciones guardadas.
function databaseTargets() {
  return JSON.parse(sql(`select coalesce(jsonb_agg(jsonb_build_object(
    'caseId', c.id, 'purchaseId', p.id, 'participantId', person.id, 'installmentNumber', n.number,
    'dueDate', case when c.case_type = 'shared' then p.purchase_date else (p.first_installment_date + make_interval(months => n.number - 1))::date end,
    'cardId', p.card_id,
    'assignedCents', case when c.case_type = 'shared' then ceil(p.amount * 100 / (select count(*) from public.reminder_case_participants where case_id = c.id))
      else div(coalesce(s.amount, 0) * 100, p.installment_count) + case when n.number <= mod(coalesce(s.amount, 0) * 100, p.installment_count) then 1 else 0 end end,
    'nominalCents', case when c.case_type = 'shared' then p.amount * 100
      else div(p.amount * 100, p.installment_count) + case when n.number <= mod(p.amount * 100, p.installment_count) then 1 else 0 end end
  ) order by c.id, p.id, n.number, person.id), '[]'::jsonb)
  from public.reminder_shared_cases c join public.reminder_shared_purchases p on p.case_id = c.id
  join public.reminder_case_participants person on person.case_id = c.id
  left join public.reminder_purchase_shares s on s.purchase_id = p.id and s.participant_id = person.id
  cross join lateral generate_series(1, case when c.case_type = 'shared' then 1 else p.installment_count end) n(number)
  where c.id in (${caseFilter})`));
}

const original = snapshot();
const before = existingRows();
assert.equal(before.applications.length, 0);
assert.equal(before.cardApplications.length, 0);
const cases = await loadCases(original);
const previews = cases.map(({ ownerId, sharedCase }) => ({ ownerId, sharedCase, plan: previewHistoricalReconstruction(sharedCase, true) }));
const sqlTargets = databaseTargets();

for (const { sharedCase, plan } of previews) {
  assert.deepEqual(plan.differences, []);
  assert.deepEqual(compareHistoricalCoverage(plan.reference, summarizeHistoricalApplications(sqlTargets.filter((target) => target.caseId === sharedCase.id), plan.applications, plan.cardApplications)), []);
  assert.equal(plan.issues.some((issue) => issue.blocking), false);
  assert.equal(plan.reference.reduce((sum, row) => sum + row.pendingCents, 0), Math.round(caseTotals(sharedCase).pending * 100));
  for (const balance of getParticipantBalances(sharedCase)) {
    assert.equal(plan.reference.filter((row) => row.participantId === balance.id).reduce((sum, row) => sum + row.pendingCents, 0), Math.round(balance.pending * 100));
  }
  for (const credit of plan.credits) {
    const payment = sharedCase.payments.find((item) => item.id === credit.paymentId);
    const applied = plan.applications.filter((item) => item.paymentId === credit.paymentId).reduce((sum, item) => sum + item.amountCents, 0);
    const used = sharedCase.allocations.filter((item) => item.paymentId === credit.paymentId).reduce((sum, item) => sum + Math.round(item.amount * 100), 0);
    assert.equal(applied + credit.creditPendingCents, Math.round(payment.amount * 100));
    assert.equal(credit.fundsPendingCents + used, Math.round(payment.amount * 100));
  }
  for (const excess of plan.cardExcess) {
    const allocation = sharedCase.allocations.find((item) => item.id === excess.fundAllocationId);
    const sourceApplications = plan.cardApplications.filter((item) => item.fundAllocationId === excess.fundAllocationId);
    assert.ok(sourceApplications.every((item) => item.cardId === allocation.cardId && item.paymentId === allocation.paymentId && item.participantId === excess.participantId));
    const applied = sourceApplications.reduce((sum, item) => sum + item.amountCents, 0);
    assert.equal(applied + excess.excessCents, Math.round(allocation.amount * 100));
  }
  assert.equal(plan.credits.reduce((sum, item) => sum + item.fundsPendingCents, 0), Math.round(caseTotals(sharedCase).unallocated * 100));
  assert.equal(plan.cardApplications.reduce((sum, item) => sum + item.amountCents, 0) + plan.cardExcess.reduce((sum, item) => sum + item.excessCents, 0), Math.round(caseTotals(sharedCase).cardPaid * 100));
  console.log(`PREVIA ${sharedCase.title}: ${plan.targets.length} obligaciones, ${plan.differences.length} diferencias`);
  for (const issue of plan.issues) console.log(`  ${issue.detail}`);
}
assert.deepEqual(existingRows(), before, "La vista previa no escribe en la base");
assert.deepEqual(snapshot(), original);

const partial = previews.find(({ sharedCase }) => sharedCase.id === id(1001));
assert.deepEqual(partial.sharedCase.purchases.map((item) => item.id), [id(1202), id(1201), id(1203)]);
assert.equal(partial.plan.reference[0].purchaseId, id(1202));
assert.equal(partial.plan.reference[0].receivedCents, 4000);
assert.equal(partial.plan.reference.find((row) => row.purchaseId === id(1201) && row.installmentNumber === 2).pendingCents, 500);
assert.equal(partial.plan.reference.find((row) => row.purchaseId === id(1203)).cardPaidCents, 3000);
assert.equal(partial.plan.reference.find((row) => row.purchaseId === id(1203)).receivedCents, 0);
const reverse = previewHistoricalReconstruction({ ...partial.sharedCase, purchases: [partial.sharedCase.purchases[1], partial.sharedCase.purchases[0], partial.sharedCase.purchases[2]] }, true);
assert.deepEqual(reverse.differences, []);
assert.ok(compareHistoricalCoverage(partial.plan.reference, reverse.reference).length > 0);
const ambiguous = previewHistoricalReconstruction(partial.sharedCase, false);
assert.ok(ambiguous.issues.some((issue) => issue.blocking && issue.detail.includes("no comprobado")));
console.log("OK: empate con orden observado, invertido y no comprobado (bloqueante).");

const surplus = previews.find(({ sharedCase }) => sharedCase.id === id(1002));
assert.equal(surplus.plan.credits[0].creditPendingCents, 4000);
assert.equal(surplus.plan.credits[0].fundsPendingCents, 2000);
assert.equal(surplus.plan.cardExcess[0].excessCents, 2000);
assert.equal(surplus.plan.cardExcess[0].cardId, id(22));
const basePurchase = surplus.sharedCase.purchases[0];
const later = { ...basePurchase, id: id(1999), description: "Obligación futura ficticia", amount: 30, firstInstallmentDate: "2020-02-15", shares: [{ ...basePurchase.shares[0], id: id(1998), amount: 30 }] };
const extended = previewHistoricalReconstruction({ ...surplus.sharedCase, purchases: [basePurchase, later] }, true);
assert.deepEqual(extended.differences, []);
assert.equal(extended.credits[0].creditPendingCents, 1000);
assert.equal(extended.credits[0].fundsPendingCents, 2000);
assert.equal(extended.cardExcess[0].excessCents, 0);
console.log("OK: crédito 4000, fondos 2000 y exceso TC 2000; compra futura consume cobertura, no vuelve a destinar dinero.");

const rounding = previews.find(({ sharedCase }) => sharedCase.id === id(1003));
assert.equal(rounding.plan.reference[0].nominalCents, 1);
assert.equal(rounding.plan.reference[0].displayCardPaidCents, 1);
assert.equal(rounding.plan.reference.filter((row) => row.installmentNumber === 1).reduce((sum, row) => sum + row.cardPaidCents, 0), 2);
assert.equal(rounding.plan.reference.find((row) => row.installmentNumber === 2).dueDate, "2020-02-29");
console.log("OK: cobertura individual de 2 centavos, A TC visible de 1 centavo y vencimiento bisiesto.");

const damaged = structuredClone(partial.plan.applications);
damaged[0].amountCents -= 1;
const detected = compareHistoricalCoverage(partial.plan.reference, summarizeHistoricalApplications(partial.plan.targets, damaged, partial.plan.cardApplications));
assert.ok(detected.some((difference) => difference.field === "receivedCents" && difference.deltaCents === -1));
assert.ok(detected.some((difference) => difference.field === "pendingCents" && difference.deltaCents === 1));
console.log("OK: discrepancia provocada detectada:", JSON.stringify(detected));

if (process.env.RECONSTRUCTION_PREVIEW_ONLY === "1") {
  assert.deepEqual(existingRows(), before);
  assert.deepEqual(snapshot(), original);
  console.log("Vista previa completada sin escrituras de reconstrucción.");
  process.exit(0);
}

const operations = [id(1), id(2)].map((ownerId) => {
  const ownerPlans = previews.filter((item) => item.ownerId === ownerId);
  assert.ok(ownerPlans.every(({ plan }) => !plan.issues.some((issue) => issue.blocking) && plan.differences.length === 0));
  const applications = ownerPlans.flatMap(({ plan }) => plan.applications);
  const cardApplications = ownerPlans.flatMap(({ plan }) => plan.cardApplications);
  const audit = ownerPlans.map(({ sharedCase, plan }) => ({
    caseId: sharedCase.id, purchaseOrder: sharedCase.purchases.map((item) => item.id), credits: plan.credits, cardExcess: plan.cardExcess,
    issues: plan.issues, sourceOrder: "fecha ascendente e ID; atribución histórica reconstruida",
  }));
  const hash = createHash("sha256").update(JSON.stringify({ applications, cardApplications, audit })).digest("hex");
  return { ownerId, operationId: id(1901), applications, cardApplications, audit, hash };
});

function persist(plan) {
  execFileSync(psqlPath, [...args, "-v", `plan=${JSON.stringify(plan)}`, "-f", fileURLToPath(new URL("./persist_historical_reconstruction.sql", import.meta.url))], { env, encoding: "utf8" });
}

const rowToApplication = (row) => ({ caseId: row.case_id, purchaseId: row.purchase_id, participantId: row.participant_id,
  installmentNumber: row.installment_number, paymentId: row.payment_id, amountCents: Math.round(Number(row.amount) * 100), origin: row.origin });
const rowToCardApplication = (row) => ({ ...rowToApplication(row), fundAllocationId: row.fund_allocation_id, cardId: row.card_id, sourceType: row.source_type });
const sortRows = (rows) => [...rows].sort((a, b) => JSON.stringify(a).localeCompare(JSON.stringify(b)));
// Normalizar la forma y orden de propiedades para comparar fuentes individuales y no solo totales.
const canonical = (rows) => sortRows(rows.map((row) => Object.fromEntries(Object.entries(row).sort(([a], [b]) => a.localeCompare(b)))));

const storageBefore = reconstructionStorage();
persist(operations);
const firstPersisted = existingRows();
const storageAfter = reconstructionStorage();
const persistedTargets = databaseTargets();
assert.equal(firstPersisted.operations.length, 2);
assert.equal(firstPersisted.receipts, before.receipts);
assert.equal(firstPersisted.funds, before.funds);
assert.deepEqual(snapshot(), original, "Los aportes, destinos y catálogos originales se conservan");
for (const { sharedCase, plan } of previews) {
  const applications = firstPersisted.applications.filter((row) => row.case_id === sharedCase.id).map(rowToApplication);
  const cardApplications = firstPersisted.cardApplications.filter((row) => row.case_id === sharedCase.id).map(rowToCardApplication);
  assert.deepEqual(canonical(applications), canonical(plan.applications));
  assert.deepEqual(canonical(cardApplications), canonical(plan.cardApplications));
  assert.deepEqual(compareHistoricalCoverage(plan.reference, summarizeHistoricalApplications(persistedTargets.filter((target) => target.caseId === sharedCase.id), applications, cardApplications)), []);
  console.log(`PERSISTIDO ${sharedCase.title}: ${applications.length} aplicaciones y ${cardApplications.length} coberturas TC, 0 diferencias comparables.`);
}
assert.ok(firstPersisted.cardApplications.every((row) => row.origin === "historical_reconstructed" && row.source_type === "legacy"));
assert.ok(firstPersisted.applications.every((row) => row.origin === "historical_reconstructed"));
for (const operation of operations) {
  const saved = firstPersisted.operations.find((row) => row.owner_id === operation.ownerId);
  assert.equal(saved.request_hash, operation.hash);
  assert.deepEqual(saved.result, operation.audit);
}
persist(operations);
assert.deepEqual(existingRows(), firstPersisted, "Reejecución conserva IDs, importes, créditos y excedentes");
assert.deepEqual(snapshot(), original);
console.log("OK: segunda ejecución idéntica; sin aplicaciones duplicadas, nuevas recepciones, nuevos destinos ni consumo adicional de excedentes.");
const storageRows = {
  reminder_financial_operations: firstPersisted.operations.length - before.operations.length,
  reminder_obligation_applications: firstPersisted.applications.length - before.applications.length,
  reminder_card_applications: firstPersisted.cardApplications.length - before.cardApplications.length,
};
const addedRowBytes = JSON.parse(sql(`select jsonb_build_object(
  'reminder_financial_operations', (select coalesce(sum(pg_column_size(o)),0) from public.reminder_financial_operations o where operation_type='historical_reconstruction'),
  'reminder_obligation_applications', (select coalesce(sum(pg_column_size(a)),0) from public.reminder_obligation_applications a where case_id in (${caseFilter})),
  'reminder_card_applications', (select coalesce(sum(pg_column_size(a)),0) from public.reminder_card_applications a where case_id in (${caseFilter})))`));
console.log("MEDICIÓN reconstrucción (bytes físicos PostgreSQL):", JSON.stringify({
  sample: { owners: 2, cases: cases.length, participants: original.reminder_case_participants.length,
    purchases: original.reminder_shared_purchases.length, payments: original.reminder_shared_payments.length,
    destinations: original.reminder_fund_allocations.length, obligations: previews.reduce((sum, item) => sum + item.plan.targets.length, 0) },
  tables: Object.entries(storageRows).map(([table, rowsAdded]) => ({ table, rowsAdded, rowBytes: addedRowBytes[table],
    before: storageBefore[table], after: storageAfter[table], addedBytes: storageAfter[table].totalBytes - storageBefore[table].totalBytes })),
}));
