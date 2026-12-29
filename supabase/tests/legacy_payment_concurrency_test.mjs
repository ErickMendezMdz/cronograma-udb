import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { setTimeout as delay } from "node:timers/promises";

const [psql, socket, port, dataDir, mode] = process.argv.slice(2);
assert.match(socket, /^\/tmp\/recordatorios-db\.[^/]+\/socket$/);
assert.equal(dataDir, socket.replace(/\/socket$/, "/data"));
assert.equal(port, "55432");
const args = ["-X", "-q", "-At", "-h", socket, "-p", port, "-U", "fixture_admin", "-d", "recordatorios_validation", "-v", "ON_ERROR_STOP=1"];
const env = { PATH: "/usr/bin:/bin", HOME: dataDir, LC_ALL: "C", LD_LIBRARY_PATH: process.env.PG_LOCAL_LIBRARY_PATH ?? "" };
function query(sql) { return execFileSync(psql, [...args, "-c", sql], { env, encoding: "utf8" }).trim(); }
assert.equal(query("select current_database() || '|' || current_user || '|' || current_setting('data_directory') || '|' || (inet_server_addr() is null)::text || '|' || (current_setting('listen_addresses') = '')::text"),
  `recordatorios_validation|fixture_admin|${dataDir}|true|true`);

function request(name, hold, operation) {
  const sql = `begin; set local role authenticated; select set_config('request.jwt.claim.sub', fixture.id(1)::text, true);
    select ${operation}; ${hold ? "select pg_sleep(3);" : ""} commit;`;
  // Entrada por stdin: psql muestra cada resultado, incluso antes del COMMIT.
  const child = spawn(psql, args, { env: { ...env, PGAPPNAME: name } });
  let output = "";
  let error = "";
  child.stdout.on("data", (chunk) => { output += chunk; });
  child.stderr.on("data", (chunk) => { error += chunk; });
  child.stdin.end(`${sql}\n`);
  return new Promise((resolve, reject) => {
    child.on("error", reject);
    child.on("close", (code) => {
      if (code !== 0) reject(new Error(error));
      else {
        const result = output.split("\n").find((line) => line.startsWith("{"));
        if (!result) reject(new Error(`No llegó el resultado de ${name}: ${output}`));
        else resolve(JSON.parse(result));
      }
    });
  });
}

async function waitFor(queryText) {
  for (let attempt = 0; attempt < 100; attempt++) {
    if (query(queryText) === "t") return;
    await delay(20);
  }
  throw new Error(`No se observó el estado de concurrencia esperado: ${queryText}`);
}

async function concurrentPair(firstOperation, secondOperation) {
  const first = request("fixture-rpc-first", true, firstOperation);
  await waitFor("select exists(select 1 from pg_stat_activity where application_name='fixture-rpc-first' and wait_event='PgSleep')");
  const second = request("fixture-rpc-second", false, secondOperation);
  await waitFor("select exists(select 1 from pg_stat_activity where application_name='fixture-rpc-second' and wait_event_type='Lock' and wait_event='advisory')");
  return Promise.all([first, second]);
}

if (mode === "dot-purchases") {
  const confirmation = "fixture.decide(fixture.draft(11))";
  const [first, second] = await concurrentPair(confirmation, confirmation);
  assert.equal(first.state, "verified");
  assert.deepEqual(second, first);
  assert.equal(query("select count(*) from public.reminder_shared_cases where title='Concurrente'"), "1");
  assert.equal(query("select count(*) from public.reminder_shared_purchases where description='Concurrente'"), "1");
  assert.equal(query("select count(*) from public.reminder_purchase_shares where purchase_id=(select id from public.reminder_shared_purchases where description='Concurrente')"), "1");
  console.log("OK: dos confirmaciones simultáneas devuelven el mismo caso, compra y reparto.");
} else if (mode === "card-reversal") {
  const [paid, rejected] = await concurrentPair(
    "public.reminder_pay_card(fixture.id(1),fixture.id(3021),fixture.id(2903),fixture.id(2923),fixture.id(2913),1,(select id from public.reminder_obligation_applications where operation_id=fixture.id(3020)),5,'2020-03-22','Abono concurrente')",
    "fixture.expect_card_reversal_conflict($$ select public.reminder_reverse_application(fixture.id(1),fixture.id(3022),(select id from public.reminder_obligation_applications where operation_id=fixture.id(3020)),'Reversión concurrente') $$)");
  assert.equal(paid.status, "confirmed");
  assert.equal(rejected.rejected, true);
  assert.equal(query("select count(*) from public.reminder_financial_operations where id=fixture.id(3022)"), "0");
  assert.equal(query("select count(*) from public.reminder_obligation_applications where operation_id=fixture.id(3020) and reversed_at is null"), "1");
  console.log("OK: abono real y reversión concurrentes; el abono confirmó primero y la reversión fue rechazada.");
} else if (mode === "distributions") {
  const [first, second] = await concurrentPair(
    "fixture.confirm_distribution(2951, fixture.receipt_id(2950), jsonb_build_array(fixture.target(2903,2923,2913,80)), (select plan from fixture.distribution_previews where name='concurrent_a'))",
    "fixture.confirm_distribution(2952, fixture.receipt_id(2950), jsonb_build_array(fixture.target(2904,2924,2914,70)), (select plan from fixture.distribution_previews where name='concurrent_b'))");
  assert.equal(first.status, "confirmed");
  assert.equal(second.status, "review_required");
  assert.equal(second.preview.status, "insufficient_remaining");
  assert.equal(second.preview.available_cents, 2000);
  assert.equal(second.preview.applied_cents, 0);
  assert.equal(query("select count(*) from public.reminder_financial_operations where id=fixture.id(2952)"), "0");
  assert.equal(Number(query("select sum(amount) from public.reminder_shared_payments where receipt_id=fixture.receipt_id(2950)")), 80);
  assert.equal(Number(query("select amount from public.reminder_payment_receipts where id=fixture.receipt_id(2950)")), 100);
  console.log("OK: distribuciones simultáneas por 80 y 70 de recepción de 100; segunda observó remanente de 20 y no escribió.");
} else if (mode === "receipts") {
  const [legacy, blockedReceipt] = await concurrentPair(
    "fixture.call_payment(2820, 40, 'account', 2604, 2615, 11)",
    "fixture.confirm_receipt(2821, 80, jsonb_build_array(fixture.target(2604,2704,2615,80)), (select plan from fixture.receipt_previews where name='concurrent_legacy'))");
  assert.equal(typeof legacy.payment_id, "string");
  assert.equal(blockedReceipt.status, "reconciliation_required");
  const [receipt, blockedLegacy] = await concurrentPair(
    "fixture.confirm_receipt(2822, 80, jsonb_build_array(fixture.target(2605,2705,2616,80)), (select plan from fixture.receipt_previews where name='concurrent_receipt'))",
    "fixture.expect_legacy_receipt_conflict($$ select fixture.call_payment(2823, 40, 'account', 2605, 2616, 11) $$)");
  assert.equal(receipt.status, "confirmed");
  assert.equal(blockedLegacy.rejected, true);
  assert.equal(query("select count(*) from public.reminder_financial_operations where id in (fixture.id(2821),fixture.id(2823))"), "0");
  assert.equal(Number(query("select sum(amount) from public.reminder_obligation_applications where operation_id=fixture.id(2822)")), 80);
  console.log("OK: recepción y aporte tradicional concurrentes, ambos órdenes respetaron el bloqueo y evitaron mezclar cobertura sin conciliar.");
} else if (mode === "destinations") {
  const scenarios = [
    {
      payment: 2550, first: 2551, second: 2552, used: 70, amount: 100,
      firstSql: "fixture.create_destination(2551, fixture.created_payment(2550), 70)",
      secondSql: "fixture.create_destination(2552, fixture.created_payment(2550), 40)",
    },
    {
      payment: 2560, first: 2561, second: 2562, used: 70, amount: 100,
      firstSql: "fixture.create_destination(2561, fixture.created_payment(2560), 70)",
      secondSql: "fixture.edit_payment(2562, fixture.created_payment(2560), 50)",
    },
    {
      payment: 2570, first: 2571, second: 2572, used: 0, amount: 50,
      firstSql: "fixture.edit_payment(2571, fixture.created_payment(2570), 50)",
      secondSql: "fixture.create_destination(2572, fixture.created_payment(2570), 60)",
    },
  ];
  for (const scenario of scenarios) {
    const [firstResult, secondResult] = await concurrentPair(
      scenario.firstSql, `fixture.expect_destination_conflict($$ select ${scenario.secondSql} $$)`);
    assert.equal(typeof firstResult.payment_id, "string");
    assert.equal(secondResult.rejected, true);
    assert.equal(query(`select count(*) from public.reminder_financial_operations where owner_id=fixture.id(1) and id=fixture.id(${scenario.first})`), "1");
    assert.equal(query(`select count(*) from public.reminder_financial_operations where owner_id=fixture.id(1) and id=fixture.id(${scenario.second})`), "0");
    assert.equal(query(`select amount from public.reminder_shared_payments where id=fixture.created_payment(${scenario.payment})`), scenario.amount.toFixed(2));
    assert.equal(Number(query(`select coalesce(sum(amount),0) from public.reminder_fund_allocations where payment_id=fixture.created_payment(${scenario.payment})`)), scenario.used);
  }
  console.log("OK: tres pares concurrentes; destinos en competencia y reducción de aporte en ambos órdenes respetaron el saldo vigente.");
} else {
  const corrections = mode === "corrections";
  const createRequest = "fixture.call_payment(2201, 7.77, 'direct_card', 32, 43, null, 21)";
  const [firstResult, secondResult] = await concurrentPair(
    corrections ? "fixture.edit_payment(2341, fixture.created_payment(2340), 30, 'direct_card', 32, 43, null, 21)" : createRequest,
    corrections ? "fixture.remove_payment(2342, fixture.created_payment(2340))" : createRequest);
  if (corrections) {
    assert.equal(secondResult.payment_id, firstResult.payment_id);
    assert.equal(secondResult.deleted, true);
    assert.equal(query("select count(*) from public.reminder_shared_payments where id=fixture.created_payment(2340)"), "0");
    assert.equal(query("select count(*) from public.reminder_fund_allocations where payment_id=fixture.created_payment(2340)"), "0");
    assert.equal(query("select count(*) from public.reminder_financial_operations where owner_id=fixture.id(1) and id in (fixture.id(2341),fixture.id(2342))"), "2");
    console.log("OK: edición y eliminación simultáneas; la eliminación esperó el bloqueo advisory y ambas confirmaron en orden.");
  } else {
    assert.deepEqual(secondResult, firstResult);
    assert.equal(query("select count(*) from public.reminder_shared_payments where notes='Aporte ficticio 2201'"), "1");
    assert.equal(query("select count(*) from public.reminder_financial_operations where owner_id=fixture.id(1) and id=fixture.id(2201)"), "1");
    assert.equal(query("select count(*) from public.reminder_fund_allocations where payment_id=(select id from public.reminder_shared_payments where notes='Aporte ficticio 2201')"), "1");
    console.log("OK: dos sesiones reales; segunda esperó el bloqueo advisory y ambas recibieron los mismos IDs, sin filas duplicadas.");
  }
}
