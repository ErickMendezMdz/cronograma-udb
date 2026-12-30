import assert from "node:assert/strict";
import { register } from "node:module";
import test from "node:test";
import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";

register("./typescript-loader.mjs", import.meta.url);

const { caseTotals, formatMoney, getInstallmentCoverage, getInstallments, getParticipantBalances, usesDistributedPayment } =
  await import("../utils.ts");
const { getPersonBalances } = await import("../personBalances.ts");
const { InstallmentCaseDetail } = await import("../components/InstallmentCaseDetail.tsx");
const { DistributedPaymentsPanel } = await import("../components/DistributedPaymentsPanel.tsx");
const { SharedCaseDetail } = await import("../components/SharedCaseDetail.tsx");
const { createPayment, updatePayment, deletePayment, createAllocation, updateAllocation, deleteAllocation, confirmManual, loadReminderData } = await import("../services/remindersService.ts");

const participant = { id: "participant-1", name: "Persona ficticia", isOwner: false };
const card = { id: "card-1", name: "Tarjeta ficticia", bank: "Banco ficticio", cutDay: 10, dueDay: 20, active: true };
const account = { id: "account-1", name: "Cuenta ficticia", bank: "Banco ficticio", accountType: "savings", active: true };

test("creación tradicional: conserva la clave tras respuesta perdida y la renueva después de confirmar", async () => {
  const values = new Map();
  const storage = { getItem: (key) => values.get(key) ?? null, setItem: (key, value) => values.set(key, value), removeItem: (key) => values.delete(key) };
  const requests = [];
  const input = { caseId: "case-1", participantId: participant.id, amount: 12.34, paidAt: "2020-01-14",
    method: " Transferencia ", notes: " Nota ficticia ", route: "direct_card", cardId: card.id, accountId: account.id };
  const client = {
    async rpc(name, request) {
      assert.equal(name, "reminder_create_payment");
      requests.push(request);
      if (requests.length === 1) throw new Error("Respuesta perdida");
      if (requests.length === 2) return { data: null, error: { message: "Red no disponible" } };
      return { data: { payment_id: "fixture-payment", allocation_id: "fixture-destination" }, error: null };
    },
  };
  await assert.rejects(createPayment(client, "owner-1", input, storage), /Respuesta perdida/);
  assert.equal(values.size, 1);
  assert.equal((await createPayment(client, "owner-1", input, storage)).error.message, "Red no disponible");
  assert.equal(values.size, 1);
  assert.equal((await createPayment(client, "owner-1", input, storage)).error, null);
  assert.equal(values.size, 0);
  assert.equal(requests[0].p_operation_id, requests[1].p_operation_id);
  assert.equal(requests[0].p_operation_id, requests[2].p_operation_id);
  assert.equal(requests[0].p_account_id, null);
  assert.equal(requests[0].p_card_id, card.id);
  assert.equal(requests[0].p_amount, 12.34);
  assert.equal(requests[0].p_method, "Transferencia");
  assert.equal(requests[0].p_notes, "Nota ficticia");
  await createPayment(client, "owner-1", input, storage);
  assert.notEqual(requests[0].p_operation_id, requests[3].p_operation_id);
  assert.equal(values.size, 0);
});

test("corrección tradicional: edición y eliminación reintentan con claves distintas por operación", async () => {
  const values = new Map();
  const storage = { getItem: (key) => values.get(key) ?? null, setItem: (key, value) => values.set(key, value), removeItem: (key) => values.delete(key) };
  const requests = [];
  const input = { caseId: "case-1", participantId: participant.id, amount: 18.25, paidAt: "2020-01-14",
    method: "Transferencia", notes: "", route: "account", accountId: account.id };
  const client = {
    async rpc(name, request) {
      requests.push({ name, ...request });
      if (requests.length % 2 === 1) throw new Error("Respuesta perdida");
      return { data: { payment_id: request.p_payment_id, deleted: name === "reminder_delete_payment" }, error: null };
    },
  };
  await assert.rejects(updatePayment(client, "owner-1", "payment-1", input, storage), /Respuesta perdida/);
  assert.equal((await updatePayment(client, "owner-1", "payment-1", input, storage)).error, null);
  await assert.rejects(deletePayment(client, "owner-1", "payment-1", storage), /Respuesta perdida/);
  assert.equal((await deletePayment(client, "owner-1", "payment-1", storage)).error, null);
  assert.equal(requests[0].name, "reminder_update_payment");
  assert.equal(requests[2].name, "reminder_delete_payment");
  assert.equal(requests[0].p_operation_id, requests[1].p_operation_id);
  assert.equal(requests[2].p_operation_id, requests[3].p_operation_id);
  assert.notEqual(requests[0].p_operation_id, requests[2].p_operation_id);
  assert.equal(requests[0].p_payment_id, "payment-1");
  assert.equal(requests[0].p_amount, 18.25);
  assert.equal(values.size, 0);
});

test("destinos tradicionales: reintentos conservan la clave y separan las tres operaciones", async () => {
  const values = new Map();
  const storage = { getItem: (key) => values.get(key) ?? null, setItem: (key, value) => values.set(key, value), removeItem: (key) => values.delete(key) };
  const requests = [];
  const input = { caseId: "case-1", paymentId: "payment-1", amount: 18.25, allocatedAt: "2020-01-14",
    destinationType: "savings", accountId: account.id, cardId: card.id, notes: " Nota ficticia " };
  const client = {
    async rpc(name, request) {
      requests.push({ name, ...request });
      if (requests.length % 2 === 1) throw new Error("Respuesta perdida");
      return { data: { allocation_id: "destination-1", payment_id: "payment-1", deleted: name === "reminder_delete_allocation" }, error: null };
    },
  };
  const calls = [
    () => createAllocation(client, "owner-1", input, storage),
    () => updateAllocation(client, "owner-1", "destination-1", { ...input, destinationType: "card" }, storage),
    () => deleteAllocation(client, "owner-1", "destination-1", storage),
  ];
  for (const call of calls) {
    await assert.rejects(call(), /Respuesta perdida/);
    assert.equal((await call()).error, null);
  }
  assert.deepEqual(requests.map(({ name }) => name), ["reminder_create_allocation", "reminder_create_allocation",
    "reminder_update_allocation", "reminder_update_allocation", "reminder_delete_allocation", "reminder_delete_allocation"]);
  for (const index of [0, 2, 4]) assert.equal(requests[index].p_operation_id, requests[index + 1].p_operation_id);
  assert.equal(new Set(requests.map(({ p_operation_id }) => p_operation_id)).size, 3);
  assert.equal(requests[0].p_card_id, null);
  assert.equal(requests[0].p_account_id, account.id);
  assert.equal(requests[0].p_notes, "Nota ficticia");
  assert.equal(requests[2].p_account_id, null);
  assert.equal(requests[2].p_card_id, card.id);
  assert.equal(requests[2].p_payment_id, "payment-1");
  assert.equal(requests[2].p_allocation_id, "destination-1");
  assert.equal(values.size, 0);
});

function purchase(id, amount, installmentCount = 1, firstInstallmentDate = "2020-01-15", responsible = participant) {
  return {
    id,
    description: `Compra ${id}`,
    purchaseDate: "2020-01-01",
    amount,
    firstOpportunity: firstInstallmentDate,
    secondOpportunity: "2020-03-15",
    cardId: card.id,
    installmentCount,
    firstInstallmentDate,
    shares: [{ id: `share-${id}`, participantId: responsible.id, amount }],
  };
}

function payment(amount, participantId = participant.id) {
  return {
    id: "payment-1",
    participantId,
    amount,
    paidAt: "2020-01-10",
    method: "Transferencia",
    route: "account",
    accountId: account.id,
    cardId: null,
    notes: "",
  };
}

function cardAllocation(amount) {
  return {
    id: "allocation-1",
    paymentId: "payment-1",
    amount,
    allocatedAt: "2020-01-12",
    destinationType: "card",
    cardId: card.id,
    accountId: null,
    notes: "",
  };
}

function sharedCase(purchases, payments, allocations = [], participants = [participant]) {
  return {
    id: "case-1",
    caseType: "installment",
    title: "Caso ficticio",
    notes: "",
    status: "active",
    createdAt: "2020-01-01",
    participants,
    purchases,
    payments,
    allocations,
  };
}

test("el primer pago directo abre la compra de la tarjeta elegida, incluso sin aplicaciones previas", () => {
  const data = sharedCase([purchase("A", 240.42, 2), { ...purchase("B", 50), cardId: "otra-tarjeta" }], []);
  const initial = { ...payment(120.21), caseId: data.id, route: "direct_card", cardId: card.id, accountId: null };
  assert.equal(usesDistributedPayment(initial, data), true);
  assert.equal(usesDistributedPayment({ ...initial, route: "account" }, data), false);
  const html = renderToStaticMarkup(createElement(DistributedPaymentsPanel, {
    initial, cases: [data], accounts: [account], ownerId: "owner-1", reload: async () => {}, onClose() {},
  }));
  assert.match(html, /Confirmar pago directo/);
  assert.match(html, /Compra A/);
  assert.doesNotMatch(html, /Compra B|Cuenta receptora|Confirmar recepción/);
});

test("el redondeo cambia solo las cuotas de la compra y del responsable indicado", () => {
  const data = sharedCase([purchase("Galvanissa", 39.42, 3, "2026-12-15")], []);
  const coverage = { case_id: data.id, purchase_id: "Galvanissa", participant_id: participant.id,
    historical_received_cents: 0, historical_card_cents: 0 };
  data.coverage = [
    { ...coverage, installment_number: 1, received_cents: 1313, card_cents: 1313, rounding_cents: -1 },
    { ...coverage, installment_number: 3, received_cents: 0, card_cents: 0, rounding_cents: 1 },
  ];
  const rows = getInstallmentCoverage(data);
  assert.deepEqual(rows.map(row => row.dueDate), ["2026-12-15", "2027-01-15", "2027-02-15"]);
  assert.deepEqual(rows.map(row => row.totalCents), [1313, 1314, 1315]);
  assert.equal(rows[0].participantCoverage[participant.id].pendingCents, 0);
  assert.equal(rows[0].cardSharesCovered, true);
  assert.equal(rows[2].paidToCardCents, 0);
  assert.equal(rows.reduce((total, row) => total + row.totalCents, 0), 3942);
  assert.equal(data.purchases[0].amount, 39.42);
});

function renderCaseDetail(data) {
  const noMutation = async () => false;
  const detail = data.caseType === "shared" ? SharedCaseDetail : InstallmentCaseDetail;
  return renderToStaticMarkup(createElement(detail, {
    sharedCase: data,
    cards: [card],
    accounts: [account],
    saving: false,
    onAddPurchase: noMutation,
    onPayment: noMutation,
    onUpdatePayment: noMutation,
    onAllocation: noMutation,
    onUpdateAllocation: noMutation,
    onDeletePayment: noMutation,
    onDeleteAllocation: noMutation,
    onDeletePurchase: noMutation,
    onUpdateCase: noMutation,
    onUpdatePurchase: noMutation,
    onUpdateParticipantName: noMutation,
    onDeleteParticipant: noMutation,
    onDeleteCase: noMutation,
    onToggleClosed: noMutation,
    onBack: () => {},
  }));
}

// Renderiza el calendario que consume el cálculo de cobertura del dominio.
// Solo extrae las celdas de su calendario, sin repetir el reparto financiero.
function calendarRows(data) {
  const markup = renderCaseDetail(data);
  const body = markup.match(/<tbody>([\s\S]*?)<\/tbody>/)?.[1];
  assert.ok(body, "El calendario debe contener filas");

  return [...body.matchAll(/<tr\b[^>]*>([\s\S]*?)<\/tr>/g)].map(([, row]) =>
    [...row.matchAll(/<td\b[^>]*>([\s\S]*?)<\/td>/g)].map(([, cell]) =>
      cell.replace(/<[^>]*>/g, "").trim(),
    ),
  );
}

function participantRow(cells) {
  return {
    purchase: cells[1],
    installment: cells[2],
    participant: cells[3],
    received: cells[4],
    cardPaid: cells[5],
    status: cells[6],
  };
}

test("cuota parcial: $20 recibidos de $50 dejan $30 pendientes", () => {
  const data = sharedCase([purchase("A", 100, 2)], [payment(20)]);
  const [balance] = getParticipantBalances(data);
  assert.equal(balance.assigned, 100);
  assert.equal(balance.paid, 20);
  assert.equal(balance.pending, 80);
  assert.equal(getPersonBalances([data], "2020-01-20")[0].currentPending, 30);
  assert.equal(getPersonBalances([data], "2020-01-01")[0].currentPending, 30);
  assert.deepEqual(getInstallmentCoverage(data)[0].participantCoverage[participant.id], {
    dueCents: 5000,
    receivedCents: 2000,
    pendingCents: 3000,
    cardPaidCents: 0,
    pendingToCardCents: 5000,
  });
  assert.deepEqual(calendarRows(data).map(participantRow), [
    { purchase: "Compra A", installment: "1/2", participant: `Abonó ${formatMoney(20)} · falta ${formatMoney(30)}`, received: formatMoney(20), cardPaid: formatMoney(0), status: `Falta: ${participant.name}` },
    { purchase: "Compra A", installment: "2/2", participant: `Pendiente ${formatMoney(50)}`, received: formatMoney(0), cardPaid: formatMoney(0), status: `Falta: ${participant.name}` },
  ]);
});

test("un segundo aporte de $50 completa la cuota con $20 previos y abona $20 a la siguiente", () => {
  const first = payment(20);
  const second = { ...payment(50), id: "payment-2", paidAt: "2020-01-11" };
  const data = sharedCase([purchase("A", 100, 2)], [first, second]);
  const rows = calendarRows(data).map(participantRow);
  assert.equal(rows[0].participant, `Pagó ${formatMoney(50)}`);
  assert.equal(rows[0].status, "Completo");
  assert.equal(rows[1].participant, `Abonó ${formatMoney(20)} · falta ${formatMoney(30)}`);
  assert.equal(getParticipantBalances(data)[0].pending, 30);
  assert.equal(getPersonBalances([data], "2020-01-20")[0].currentPending, 0);
});

test("vencimientos iguales: cambiar el orden de entrada cambia la compra cubierta", () => {
  const a = purchase("A", 50);
  const b = purchase("B", 50);

  for (const purchases of [[a, b], [b, a]]) {
    const data = sharedCase(purchases, [payment(50)], [cardAllocation(30)]);
    assert.deepEqual(getInstallments(data).map((row) => row.purchaseId), purchases.map((item) => item.id));
    const rows = calendarRows(data).map(participantRow);
    assert.equal(rows[0].purchase, purchases[0].description);
    assert.equal(rows[0].participant, `Pagó ${formatMoney(50)}`);
    assert.equal(rows[0].cardPaid, formatMoney(30));
    assert.equal(rows[1].purchase, purchases[1].description);
    assert.equal(rows[1].participant, `Pendiente ${formatMoney(50)}`);
    assert.equal(rows[1].cardPaid, formatMoney(0));
    assert.equal(getParticipantBalances(data)[0].pending, 50);
  }
});

test("recibir $50 en cuenta no abona a TC; destinar $20 cambia solo la cobertura de tarjeta", () => {
  const data = sharedCase([purchase("A", 100, 2)], [payment(50)]);
  assert.equal(caseTotals(data).received, 50);
  assert.equal(caseTotals(data).cardPaid, 0);
  assert.equal(caseTotals(data).unallocated, 50);
  assert.equal(calendarRows(data).map(participantRow)[0].cardPaid, formatMoney(0));

  const allocated = { ...data, allocations: [cardAllocation(20)] };
  assert.equal(caseTotals(allocated).received, 50);
  assert.equal(caseTotals(allocated).cardPaid, 20);
  assert.equal(caseTotals(allocated).unallocated, 30);
  assert.equal(getParticipantBalances(allocated)[0].pending, 50);
  const row = calendarRows(allocated).map(participantRow)[0];
  assert.equal(row.participant, `Pagó ${formatMoney(50)}`);
  assert.equal(row.cardPaid, formatMoney(20));
});

test("excedente histórico: crédito de $40 y fondos sin destinar de $20 evolucionan por separado", () => {
  const a = purchase("A", 60);
  const data = sharedCase([a], [payment(100)], [cardAllocation(80)]);
  const initial = getParticipantBalances(data)[0];
  assert.equal(initial.paid - initial.assigned, 40);
  assert.equal(initial.pending, 0);
  assert.equal(caseTotals(data).cardPaid, 80);
  assert.equal(caseTotals(data).unallocated, 20);
  assert.equal(calendarRows(data).map(participantRow)[0].cardPaid, formatMoney(60));

  const extended = { ...data, purchases: [a, purchase("B", 30, 1, "2020-02-15")] };
  const balance = getParticipantBalances(extended)[0];
  assert.equal(balance.paid - balance.assigned, 10);
  assert.equal(balance.pending, 0);
  assert.equal(caseTotals(extended).received, 100);
  assert.equal(caseTotals(extended).cardPaid, 80);
  assert.equal(caseTotals(extended).unallocated, 20);
  const rows = calendarRows(extended).map(participantRow);
  assert.equal(rows[0].cardPaid, formatMoney(60));
  assert.equal(rows[1].participant, `Pagó ${formatMoney(30)}`);
  assert.equal(rows[1].cardPaid, formatMoney(20));
});

test("tasa cero: los $40 de excedente de Ana no reducen la deuda de $40 de Luis", () => {
  const ana = { ...participant, name: "Ana" };
  const luis = { id: "participant-2", name: "Luis", isOwner: false };
  const data = sharedCase(
    [purchase("A", 60, 1, "2020-01-15", ana), purchase("B", 40, 1, "2020-01-15", luis)],
    [payment(100)],
    [cardAllocation(30)],
    [ana, luis],
  );
  const balances = getParticipantBalances(data);
  assert.equal(balances.find((item) => item.id === ana.id).pending, 0);
  assert.equal(balances.find((item) => item.id === ana.id).paid - balances.find((item) => item.id === ana.id).assigned, 40);
  assert.equal(balances.find((item) => item.id === luis.id).pending, 40);
  assert.equal(getPersonBalances([data], "2020-01-20").find((item) => item.name === luis.name).pending, 40);
  assert.equal(caseTotals(data).pending, 40);
  assert.equal(caseTotals(data).received, 100);
  assert.equal(caseTotals(data).unallocated, 70);
  assert.equal(caseTotals(data).cardPaid, 30);
  assert.equal(renderCaseDetail(data).match(/>Por recibir<\/p><p[^>]*>([^<]+)<\/p>/)?.[1], formatMoney(40));

  const otherCase = { ...sharedCase([purchase("C", 30, 1, "2020-02-15", ana)], [], [], [ana]), id: "case-2" };
  assert.equal(getPersonBalances([data, otherCase], "2020-02-20").find((item) => item.name === ana.name).pending, 30);
  assert.equal(caseTotals(otherCase).pending, 30);
});

test("compra compartida: los $50 de excedente de Ana no reducen los $50 pendientes de Luis", () => {
  const ana = { ...participant, name: "Ana" };
  const luis = { id: "participant-2", name: "Luis", isOwner: false };
  const a = {
    ...purchase("A", 100),
    shares: [
      { id: "share-A-1", participantId: ana.id, amount: 50 },
      { id: "share-A-2", participantId: luis.id, amount: 50 },
    ],
  };
  const data = { ...sharedCase([a], [payment(100)], [cardAllocation(30)], [ana, luis]), caseType: "shared" };
  const [anaBalance, luisBalance] = getParticipantBalances(data);
  assert.equal(anaBalance.paid - anaBalance.assigned, 50);
  assert.equal(anaBalance.pending, 0);
  assert.equal(luisBalance.pending, 50);
  const luisPerson = getPersonBalances([data], "2020-01-20").find((item) => item.name === luis.name);
  assert.equal(luisPerson.pending, 50);
  assert.equal(luisPerson.currentPending, 50);
  assert.equal(caseTotals(data).pending, 50);
  assert.equal(caseTotals(data).received, 100);
  assert.equal(caseTotals(data).unallocated, 70);
  assert.equal(caseTotals(data).cardPaid, 30);
  assert.equal(renderCaseDetail(data).match(/>Pendiente<\/p><p[^>]*>([^<]+)<\/p>/)?.[1], formatMoney(50));
});

test("sin excedentes: el pendiente total se conserva en ambas modalidades y el mes sigue independiente", () => {
  const ana = { ...participant, name: "Ana" };
  const luis = { id: "participant-2", name: "Luis", isOwner: false };
  const a = {
    ...purchase("A", 100, 2),
    shares: [
      { id: "share-A-1", participantId: ana.id, amount: 50 },
      { id: "share-A-2", participantId: luis.id, amount: 50 },
    ],
  };
  const payments = [payment(30), { ...payment(20, luis.id), id: "payment-2" }];
  const installment = sharedCase([a], payments, [cardAllocation(15)], [ana, luis]);
  const shared = { ...installment, caseType: "shared", purchases: [{ ...a, installmentCount: 1 }] };

  for (const data of [installment, shared]) {
    const totals = caseTotals(data);
    assert.equal(totals.pending, 50);
    assert.equal(totals.received, 50);
    assert.equal(totals.cardPaid, 15);
    assert.equal(totals.unallocated, 35);
    const people = getPersonBalances([data], "2020-01-01");
    assert.equal(people.find((item) => item.name === ana.name).pending, 20);
    assert.equal(people.find((item) => item.name === luis.name).pending, 30);
    assert.equal(people.find((item) => item.name === ana.name).currentPending, data.caseType === "installment" ? 0 : 20);
    assert.equal(people.find((item) => item.name === luis.name).currentPending, data.caseType === "installment" ? 5 : 30);
  }
});

test("la cobertura a TC no se transfiere a otra tarjeta ni a otro responsable", () => {
  const other = { id: "participant-2", name: "Otra persona ficticia", isOwner: false };
  const a = {
    ...purchase("A", 100),
    shares: [
      { id: "share-A-1", participantId: participant.id, amount: 50 },
      { id: "share-A-2", participantId: other.id, amount: 50 },
    ],
  };
  const b = { ...purchase("B", 50, 1, "2020-02-15"), cardId: "card-2" };
  const data = sharedCase([a, b], [payment(100)], [cardAllocation(80)], [participant, other]);
  const [first, second] = getInstallmentCoverage(data);
  assert.equal(first.participantCoverage[participant.id].cardPaidCents, 5000);
  assert.equal(first.participantCoverage[other.id].cardPaidCents, 0);
  assert.equal(first.participantCoverage[other.id].pendingToCardCents, 5000);
  assert.equal(first.cardSharesCovered, false);
  assert.equal(second.collectedCents, 5000);
  assert.equal(second.paidToCardCents, 0);
  assert.equal(caseTotals(data).cardPaid, 80);
  const rows = calendarRows(data);
  assert.equal(rows[0][6], formatMoney(50));
  assert.equal(rows[1][6], formatMoney(0));
});

test("el calendario limita A TC al monto nominal y conserva las partes redondeadas", () => {
  const other = { id: "participant-2", name: "Otra persona ficticia", isOwner: false };
  const a = {
    ...purchase("A", 0.02, 2),
    shares: [
      { id: "share-A-1", participantId: participant.id, amount: 0.01 },
      { id: "share-A-2", participantId: other.id, amount: 0.01 },
    ],
  };
  const secondPayment = { ...payment(0.01, other.id), id: "payment-2" };
  const secondAllocation = { ...cardAllocation(0.01), id: "allocation-2", paymentId: secondPayment.id };
  const data = sharedCase([a], [payment(0.01), secondPayment], [cardAllocation(0.01), secondAllocation], [participant, other]);
  const [first, second] = getInstallmentCoverage(data);
  assert.equal(first.totalCents, 1);
  assert.equal(first.collectedCents, 2);
  assert.equal(first.participantCoverage[participant.id].cardPaidCents, 1);
  assert.equal(first.participantCoverage[other.id].cardPaidCents, 1);
  assert.equal(first.paidToCardCents, 1);
  assert.equal(first.cardSharesCovered, true);
  assert.equal(second.paidToCardCents, 0);
  assert.equal(caseTotals(data).cardPaid, 0.02);
  assert.equal(calendarRows(data)[0][6], formatMoney(0.01));
});

test("cobertura explícita conserva su compra, recuperaciones no duplican TC y una reversión restaura el pendiente", () => {
  const data = sharedCase([purchase("A", 50), purchase("B", 50)], [payment(20)], []);
  data.coverage = [
    { case_id: data.id, purchase_id: "A", participant_id: participant.id, installment_number: 1, received_cents: 2000, historical_received_cents: 2000, card_cents: 0, historical_card_cents: 0 },
    { case_id: data.id, purchase_id: "B", participant_id: participant.id, installment_number: 1, received_cents: 3000, historical_received_cents: 0, card_cents: 2000, historical_card_cents: 0 },
  ];
  data.managed = [{ case_id: data.id, participant_id: participant.id, paid_cents: 3000, card_cents: 2000, payment_card_cents: 0, recovered_cents: 2000 }];
  const rows = getInstallmentCoverage(data);
  assert.deepEqual(rows.map((row) => row.participantCoverage[participant.id].receivedCents), [2000, 3000]);
  assert.equal(caseTotals(data).pending, 50);
  assert.equal(caseTotals(data).cardPaid, 20);
  assert.equal(caseTotals(data).unallocated, 30);
  assert.equal(getPersonBalances([data], "2020-01-31")[0].pending, 50);
  // La fotografía recargada conserva el abono propio, pero ya no la asignación ni recuperación revertidas.
  const reloaded = { ...data, coverage: [data.coverage[0], { ...data.coverage[1], received_cents: 0 }],
    managed: [{ ...data.managed[0], paid_cents: 0, recovered_cents: 0 }] };
  assert.equal(caseTotals(reloaded).pending, 80);
  assert.equal(caseTotals(reloaded).cardPaid, 20);
  assert.equal(getPersonBalances([reloaded], "2020-01-31")[0].pending, 80);
});

test("recepción manual: conserva la confirmación ante respuesta perdida", async () => {
  const values = new Map();
  const storage = { getItem: (key) => values.get(key) ?? null, setItem: (key, value) => values.set(key, value), removeItem: (key) => values.delete(key) };
  const requests = [];
  const input = { p_account_id: "account-1", p_payer_name: "Depositante ficticio", p_amount: 150, p_received_at: "2020-01-14", p_notes: "", p_targets: [] };
  const plan = { status: "ready", applied_cents: 0, remaining_cents: 15000, recovered_cents: 0, applications: [], issues: [] };
  const client = { async rpc(name, params) {
    requests.push({ name, ...params });
    if (requests.length === 1) throw new Error("Respuesta perdida");
    return { data: { status: "confirmed", receipt_id: "recepcion-ficticia" }, error: null };
  } };
  await assert.rejects(confirmManual(client, "owner-1", null, input, plan, storage), /Respuesta perdida/);
  assert.equal(values.size, 1);
  assert.equal((await confirmManual(client, "owner-1", null, input, plan, storage)).data.status, "confirmed");
  assert.equal(requests[0].p_operation_id, requests[1].p_operation_id);
  assert.equal(values.size, 0);
});

test("recarga inicial usa sumas y abre historial heredado solo del caso elegido", async () => {
  const owner_id = "owner-1";
  const rows = {
    reminder_credit_cards: [], reminder_savings_accounts: [],
    reminder_shared_cases: [{ id: "case-1", owner_id, case_type: "installment", title: "Caso", status: "active", created_at: "2020-01-01" }],
    reminder_case_participants: [{ id: "person-1", owner_id, case_id: "case-1", name: "Ana" }],
    reminder_shared_purchases: [{ id: "purchase-1", owner_id, case_id: "case-1", amount: 100, installment_count: 1, first_installment_date: "2020-01-15", purchase_date: "2020-01-01" }],
    reminder_purchase_shares: [{ id: "share-1", owner_id, purchase_id: "purchase-1", participant_id: "person-1", amount: 100 }],
    reminder_shared_payments: [{ id: "legacy-1", owner_id, case_id: "case-1", participant_id: "person-1", amount: 20, operation_id: null }],
    reminder_fund_allocations: [],
  };
  const requested = [];
  const client = {
    from(table) {
      let data = [...rows[table]];
      const query = {
        select() { return query; },
        eq(column, value) { data = data.filter((row) => row[column] === value); return query; },
        is(column, value) { return query.eq(column, value); },
        order() { return query; },
        then(resolve, reject) { requested.push(table); return Promise.resolve({ data, error: null }).then(resolve, reject); },
      };
      return query;
    },
    async rpc(name) {
      assert.equal(name, "reminder_financial_snapshot");
      return { error: null, data: {
        legacy_paid: [{ case_id: "case-1", participant_id: "person-1", amount: 20 }],
        legacy_destinations: [], coverage: [{ case_id: "case-1", purchase_id: "purchase-1", participant_id: "person-1", installment_number: 1, received_cents: 5000, historical_received_cents: 2000, card_cents: 2000, historical_card_cents: 0 }],
        managed: [{ case_id: "case-1", participant_id: "person-1", paid_cents: 3000, card_cents: 2000, payment_card_cents: 2000, recovered_cents: 0 }], issues: [],
      } };
    },
  };
  const summary = await loadReminderData(client, owner_id);
  assert.ok(!requested.includes("reminder_shared_payments"));
  assert.ok(!requested.includes("reminder_fund_allocations"));
  assert.equal(caseTotals(summary.data.cases[0]).pending, 50);
  const detail = await loadReminderData(client, owner_id, true, "case-1");
  assert.ok(requested.includes("reminder_shared_payments"));
  assert.equal(detail.data.cases[0].payments[0].id, "legacy-1");
  assert.equal(caseTotals(detail.data.cases[0]).pending, 50);
  assert.equal(getPersonBalances(detail.data.cases, "2020-01-31")[0].pending, 50);
});

test("Dot: lectura restringida usa el cálculo por cuota del portal y el envío conserva la referencia", async () => {
  const { loadDotObligations, submitDotProposal } = await import("../services/dotService.ts");
  const requests = [];
  const snapshot = {
    accounts: [{ id: "account-1", name: "Cuenta ficticia", active: true }],
    cases: [{ id: "case-1", title: "Caso ficticio", case_type: "installment", status: "active", created_at: "2026-01-01" }],
    participants: [{ id: "person-1", case_id: "case-1", name: "Ana ficticia" }],
    purchases: [{ id: "purchase-1", case_id: "case-1", description: "Compra ficticia", amount: 100, purchase_date: "2026-01-01", first_installment_date: "2026-01-01", installment_count: 2 }],
    shares: [{ id: "share-1", purchase_id: "purchase-1", participant_id: "person-1", amount: 100 }],
    financial: { legacy_paid: [], coverage: [{ case_id: "case-1", purchase_id: "purchase-1", participant_id: "person-1", installment_number: 1, received_cents: 2500, historical_received_cents: 0 }] },
  };
  const client = {
    async rpc(name, args) {
      requests.push({ name, args });
      if (name === "reminder_dot_snapshot") return { data: snapshot, error: null };
      return { data: { proposal_id: "proposal-1", status: "pending" }, error: null };
    },
  };
  const data = await loadDotObligations(client);
  assert.deepEqual(getInstallmentCoverage(data.cases[0]).map(row => row.participantCoverage["person-1"].pendingCents), [2500, 5000]);
  assert.equal(data.accounts[0].name, "Cuenta ficticia");
  const request = { p_account_id: "account-1", p_payer_name: "Otra persona", p_amount: 25,
    p_received_at: "2026-01-01", p_notes: "", p_targets: [{ case_id: "case-1", purchase_id: "purchase-1", participant_id: "person-1", amount: 25 }] };
  await submitDotProposal(client, "FICTICIO-001", "mensaje-ficticio", request);
  await submitDotProposal(client, "FICTICIO-001", "mensaje-ficticio", request);
  assert.deepEqual(requests[1], requests[2]);
  assert.equal(requests[1].name, "reminder_dot_submit");
  assert.equal(requests[1].args.p_reference, "FICTICIO-001");
});

test("Dot: entrada compacta envía un depósito mixto con una única referencia y RPC", async () => {
  const { parseCompactDeposit, submitDotProposal } = await import("../services/dotService.ts");
  const input = {
    reference: "FICTICIO-MIXTO", email_message_id: "mensaje",
    p_account_id: "account-1", p_payer_name: "Persona ficticia", p_amount: 25, p_received_at: "2026-12-23", p_notes: "",
    p_targets: [{ case_id: "case-1", purchase_id: "purchase-1", participant_id: "person-1", amount: 20 }],
    p_spotify_targets: [{ member_id: "member-1", billing_month: "2026-12", amount: 5 }],
  };
  const parsed = parseCompactDeposit(JSON.stringify(input));
  const calls = [];
  const client = { async rpc(name, args) {
    calls.push({ name, args });
    return { data: { proposal_id: "proposal-mixed", status: "pending" }, error: null };
  } };
  assert.equal((await submitDotProposal(client, parsed.reference, parsed.email, parsed.request)).status, "pending");
  assert.equal(calls.length, 1);
  assert.equal(calls[0].name, "reminder_dot_submit_mixed");
  assert.deepEqual(calls[0].args.p_targets, input.p_targets);
  assert.deepEqual(calls[0].args.p_spotify_targets, input.p_spotify_targets);
  assert.equal(calls[0].args.p_amount, 25);
  assert.throws(() => parseCompactDeposit(JSON.stringify({ ...input, owner_id: "ajeno" })));
});

test("cuatro oportunidades representan una sola deuda y conservan el saldo por persona", () => {
  const dates = ["2027-01-15", "2027-01-30", "2027-02-15", "2027-02-28"];
  const item = {
    ...purchase("A", 100), purchaseDate: "2027-01-07", opportunities: dates,
    firstOpportunity: null, secondOpportunity: null, firstInstallmentDate: null,
    estimatedCutDate: "2027-02-06", estimatedDueDate: "2027-03-02",
  };
  const data = { ...sharedCase([item], [payment(40)]), caseType: "shared" };
  const [row] = getInstallmentCoverage(data);
  assert.equal(getInstallmentCoverage(data).length, 1);
  assert.equal(row.dueDate, item.purchaseDate);
  assert.equal(row.participantCoverage[participant.id].pendingCents, 6000);
  assert.deepEqual(getParticipantBalances(data, "2027-01-15")[0].upcomingDates, dates);
  assert.equal(getParticipantBalances(data, "2027-02-28")[0].status, "partial");
  assert.equal(getParticipantBalances(data, "2027-03-01")[0].status, "overdue");
  assert.equal(getPersonBalances([data], "2027-01-07")[0].currentPending, 60);
  assert.equal(caseTotals(data).cardPaid, 0);
  assert.equal(caseTotals(data).pending, 60);
  assert.deepEqual(caseTotals({ ...data, purchases: [{ ...item, opportunities: ["2027-03-02"] }] }), caseTotals(data));
  const paid = { ...data, payments: [payment(100)] };
  assert.deepEqual(getParticipantBalances(paid, "2027-01-15")[0].upcomingDates, []);
  assert.match(renderCaseDetail(paid), /Aporte completo/);
  assert.doesNotMatch(renderCaseDetail(paid), /Puede pagar/);
});

test("una compra vencida no convierte en vencida una oportunidad futura de otra compra", () => {
  const old = purchase("A", 50);
  const next = { ...purchase("B", 50), purchaseDate: "2020-04-01", opportunities: ["2020-04-15", "2020-04-30"] };
  const data = { ...sharedCase([next, old], []), caseType: "shared" };
  const balance = getParticipantBalances(data, "2020-04-01")[0];
  assert.equal(balance.overdueDate, "2020-03-15");
  assert.deepEqual(balance.upcomingDates, next.opportunities);
  const partial = getParticipantBalances({ ...data, payments: [payment(50)] }, "2020-04-01")[0];
  assert.equal(partial.overdueDate, null);
  assert.equal(partial.pending, 50);
  assert.deepEqual(partial.upcomingDates, next.opportunities);
});

test("lectura de calendarios heredados, vacíos y dinámicos sin fabricar fechas", async () => {
  const { assembleReminderData } = await import("../services/remindersService.ts");
  const { purchaseOpportunities } = await import("../utils.ts");
  const original = { case_id: "c", purchase_date: "2027-01-07", amount: 30, description: "Ficticia",
    first_opportunity: "2027-01-15", second_opportunity: "2027-01-30" };
  const data = assembleReminderData({
    cases: [{ id: "c", case_type: "shared", status: "active" }], participants: [{ case_id: "c", id: "a", name: "Ana" }],
    purchases: [
      { ...original, id: "old", opportunities: null },
      { ...original, id: "empty", opportunities: [] },
      { ...original, id: "new", first_opportunity: null, second_opportunity: null, opportunities: ["2027-02-10"], calendar_version: 2 },
    ],
  });
  const [old, empty, current] = data.cases[0].purchases;
  assert.deepEqual(purchaseOpportunities(old), ["2027-01-15", "2027-01-30"]);
  assert.deepEqual(purchaseOpportunities(empty), []);
  assert.deepEqual(purchaseOpportunities(current), ["2027-02-10"]);
  assert.equal(current.firstOpportunity, null);
  assert.equal(current.calendarVersion, 2);
  assert.match(renderCaseDetail(data.cases[0]), /Sin fecha definida/);
});

test("la vista previa de compra pasa la tarjeta y la corrección al servidor sin guardar", async () => {
  const { previewOpportunities } = await import("../services/remindersService.ts");
  const bankDates = { cutDate: "2027-02-06", dueDate: "2027-03-02" };
  const response = { ...bankDates, dates: ["2027-02-15"], protected: true };
  const client = { async rpc(name, args) {
    assert.equal(name, "reminder_preview_opportunities");
    assert.deepEqual(args, { p_purchase_date: "2027-01-07", p_card_id: card.id, p_purchase_id: "A",
      p_cut_date: bankDates.cutDate, p_due_date: bankDates.dueDate });
    return { data: response, error: null };
  } };
  assert.deepEqual(await previewOpportunities(client, "2027-01-07", card.id, "A", bankDates), response);
});
