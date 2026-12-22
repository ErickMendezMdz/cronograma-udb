// Lee exclusivamente artefactos ficticios de rehearse_publication.sh.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { register } from "node:module";

register("../../features/recordatorios/tests/typescript-loader.mjs", import.meta.url);
const { loadReminderData } = await import("../../features/recordatorios/services/remindersService.ts");
const { caseTotals, getInstallmentCoverage, getParticipantBalances } = await import("../../features/recordatorios/utils.ts");
const { getPersonBalances } = await import("../../features/recordatorios/personBalances.ts");
const [sourcePath, firstPath, secondPath, mode] = process.argv.slice(2);
const selective = mode === "selective";
assert.match(sourcePath, /^\/tmp\/recordatorios-db\.[^/]+\/blocked\.json$/);
const read = (path) => JSON.parse(readFileSync(path, "utf8"));
const { data } = read(sourcePath);
const owners = [...new Set(data.reminder_shared_cases.map((row) => row.owner_id))].sort();
const financials = [read(firstPath), read(secondPath)];
function client(financial) {
  return {
    from(table) {
      let rows = [...data[table]];
      const query = {
        select() { return query; },
        eq(key, value) { rows = rows.filter((row) => row[key] === value); return query; },
        is(key, value) { rows = rows.filter((row) => row[key] === value); return query; },
        order(key, options = {}) {
          const direction = options.ascending === false ? -1 : 1;
          rows.sort((a, b) => direction * (typeof a[key] === "number" ? a[key] - b[key] : String(a[key]).localeCompare(String(b[key]))));
          return query;
        },
        then(resolve, reject) { return Promise.resolve({ data: rows, error: null }).then(resolve, reject); },
      };
      return query;
    },
    rpc() { return Promise.resolve({ data: financial, error: null }); },
  };
}
function balances(item) {
  return {
    totals: Object.fromEntries(Object.entries(caseTotals(item)).map(([key, value]) => [key, Math.round(value * 100)])),
    installments: getInstallmentCoverage(item),
    participants: getParticipantBalances(item),
  };
}
let cases = 0;
let obligations = 0;
for (const [index, owner] of owners.entries()) {
  const financial = financials[index];
  assert.equal(financial.coverage.length, selective && index === 0 ? 3 : 0);
  assert.equal(financial.managed.length, 0);
  assert.ok(financial.issues.length > 0);
  const old = await loadReminderData(client(null), owner, false);
  const dashboard = await loadReminderData(client(financial), owner, true);
  assert.equal(old.error, null);
  assert.equal(dashboard.error, null);
  assert.deepEqual(getPersonBalances(dashboard.data.cases, "2020-03-01"), getPersonBalances(old.data.cases, "2020-03-01"));
  for (const item of old.data.cases) {
    const current = dashboard.data.cases.find((entry) => entry.id === item.id);
    const detail = await loadReminderData(client(financial), owner, true, item.id);
    assert.deepEqual(balances(current), balances(item));
    assert.deepEqual(balances(detail.data.cases.find((entry) => entry.id === item.id)), balances(item));
    cases++;
    obligations += getInstallmentCoverage(item).length * item.participants.length;
  }
}
assert.equal(cases, selective ? 6 : 4);
assert.equal(obligations, selective ? 14 : 11);
console.log(`Convivencia heredada: ${cases} casos, ${obligations} obligaciones; saldos de caso, persona, calendario y recarga idénticos ${selective ? "con reconstrucción selectiva" : "sin reconstruir"}.`);
