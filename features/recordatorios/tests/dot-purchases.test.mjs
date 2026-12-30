import assert from "node:assert/strict";
import { register } from "node:module";
import test from "node:test";
import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";

register("./typescript-loader.mjs", import.meta.url);
const { decideDirectProposal, decidePurchaseProposal, reopenDirectProposal, reviewDirectRounding, submitCompactProposal } = await import("../services/dotService.ts");
const { DotPurchaseSummary } = await import("../components/DotPurchaseSummary.tsx");

const draft = {
  id: "proposal-1", revision: 2, status: "pending", state: null,
  preview: {
    title: "Caso ficticio", caseType: "shared", caseId: null, card: null,
    purchase: { description: "Compra ficticia", purchaseDate: "2027-01-07", amount: 25,
      calendar: { dates: ["2027-01-15", "2027-01-30"], cutDate: null, dueDate: null } },
    participants: [{ name: "Ana", amount: 25 }], duplicates: [],
  },
};
const approved = { ...draft, status: "approved", caseId: "case-1", purchaseId: "purchase-1", state: "verified" };

test("Dot conserva la clave y solo envía el borrador o la corrección", async () => {
  const calls = [];
  const client = { async rpc(name, args) { calls.push({ name, args }); return { data: draft }; } };
  const request = { kind: "purchase", requestId: "00000000-0000-4000-8000-000000000001",
    purchase: { caseType: "shared", title: "Caso", participantNames: ["Ana"], amount: 25, purchaseDate: "2027-01-07", cardId: null, description: "Compra" } };
  await submitCompactProposal(client, JSON.stringify(request));
  await submitCompactProposal(client, JSON.stringify(request));
  await submitCompactProposal(client, JSON.stringify({ ...request, revision: 1, purchase: { ...request.purchase, amount: 30 } }));
  assert.deepEqual(calls[0], calls[1]);
  assert.equal(calls[2].args.p_revision, 1);
  assert.equal(calls[2].args.p_request_id, calls[0].args.p_request_id);
  assert.ok(calls.every(call => call.name === "reminder_dot_purchase_submit"));
  await assert.rejects(submitCompactProposal(client, JSON.stringify({ ...request, approved: true })));
  assert.equal(calls.length, 3);
});

test("Dot propone un pago directo sin cuenta y el propietario aprueba la revisión exacta", async () => {
  const calls = [];
  const client = { async rpc(name, args) { calls.push({ name, args }); return { data: { status: "pending" } }; } };
  const input = { kind: "direct_card", reference: "FICTICIO-01", case_id: "c", purchase_id: "b",
    participant_id: "u", card_id: "t", amount: 120.21, paid_at: "2026-12-20" };
  await submitCompactProposal(client, JSON.stringify(input));
  await assert.rejects(submitCompactProposal(client, JSON.stringify({ ...input, p_account_id: "cuenta" })));
  await assert.rejects(submitCompactProposal(client, JSON.stringify({ ...input, approved: true })));
  assert.deepEqual(calls, [{ name: "reminder_dot_submit_direct", args: {
    p_reference: input.reference, p_case_id: "c", p_purchase_id: "b", p_participant_id: "u",
    p_card_id: "t", p_amount: 120.21, p_paid_at: input.paid_at,
  } }]);
  const preview = { applications: [{ installment_number: 1, amount_cents: 12021 }] };
  await decideDirectProposal(client, { id: "p", revision: 2, preview }, "approved", false);
  assert.deepEqual(calls[1], { name: "reminder_dot_direct_decide", args: {
    p_proposal_id: "p", p_revision: 2, p_expected_preview: preview, p_decision: "approved", p_distinct: false,
  } });
});

test("una transferencia a TC se envía completa y rechaza una suma distinta", async () => {
  const calls = [];
  const client = { async rpc(name, args) { calls.push({ name, args }); return { data: { status: "pending" } }; } };
  const targets = [
    { case_id: "c", purchase_id: "cartera", participant_id: "u", amount: 120.21 },
    { case_id: "c", purchase_id: "galvanissa", participant_id: "u", amount: 13.13 },
  ];
  const input = { kind: "direct_card", reference: "TC-133", card_id: "t", paid_at: "2026-12-22", amount: 133.34, targets };
  await submitCompactProposal(client, JSON.stringify(input));
  await assert.rejects(submitCompactProposal(client, JSON.stringify({ ...input, amount: 133.35 })));
  await assert.rejects(submitCompactProposal(client, JSON.stringify({ ...input, case_id: "c" })));
  assert.deepEqual(calls, [{ name: "reminder_dot_submit_direct_multi", args: {
    p_reference: "TC-133", p_card_id: "t", p_paid_at: "2026-12-22", p_amount: 133.34, p_targets: targets,
  } }]);
});

test("reabrir solo solicita la revisión del pago rechazado y conserva su identificador", async () => {
  const calls = [];
  const rejected = { id: "p", revision: 1, reference: "TC-133", status: "rejected", preview: { applications: [] } };
  const client = { async rpc(name, args) {
    calls.push({ name, args });
    return { data: { ...rejected, status: "pending", revision: 2 } };
  } };
  const result = await reopenDirectProposal(client, rejected);
  assert.deepEqual(calls, [{ name: "reminder_dot_reopen_direct", args: {
    p_proposal_id: rejected.id, p_revision: rejected.revision, p_expected_preview: rejected.preview,
  } }]);
  assert.equal(result.status, "pending");
  assert.equal(result.reference, rejected.reference);
  assert.equal(result.id, rejected.id);
});

test("el redondeo revisa la propuesta existente y requiere una aprobación posterior", async () => {
  const calls = [];
  const client = { async rpc(name, args) { calls.push({ name, args }); return { data: { status: "review_required" } }; } };
  const proposal = { id: "p", revision: 1, reference: "TC-133", preview: { applications: [] } };
  await reviewDirectRounding(client, proposal, "galvanissa", 1);
  assert.deepEqual(calls, [{ name: "reminder_dot_review_rounding", args: {
    p_proposal_id: "p", p_revision: 1, p_expected_preview: proposal.preview, p_purchase_id: "galvanissa", p_source: 1,
  } }]);
});

test("la entrada compacta de depósitos mantiene la RPC mixta", async () => {
  const calls = [];
  const client = { async rpc(name, args) { calls.push({ name, args }); return { data: { status: "pending" } }; } };
  await submitCompactProposal(client, JSON.stringify({ reference: "FICTICIO", p_account_id: "account",
    p_payer_name: "Ana", p_amount: 25, p_received_at: "2027-01-07", p_notes: "", p_targets: [],
    p_spotify_targets: [{ member_id: "member", billing_month: "2027-01", amount: 25 }] }));
  assert.equal(calls[0].name, "reminder_dot_submit_mixed");
  assert.equal(calls[0].args.p_reference, "FICTICIO");
});

test("Erick confirma la revisión exacta y verifica el registro con una lectura independiente", async () => {
  const calls = [];
  const client = { async rpc(name, args) { calls.push({ name, args }); return { data: approved }; } };
  assert.equal((await decidePurchaseProposal(client, draft, "approved")).state, "verified");
  assert.deepEqual(calls, [
    { name: "reminder_dot_purchase_decide", args: { p_proposal_id: draft.id, p_revision: 2,
      p_expected_preview: draft.preview, p_decision: "approved", p_distinct: false } },
    { name: "reminder_dot_purchase_result", args: { p_proposal_id: draft.id } },
  ]);
});

test("sin verificación, con cambios o tras eliminar, no se declara éxito", async () => {
  for (const current of [null, { ...approved, purchaseId: "other" }, { ...approved, revision: 3 }]) {
    const client = { async rpc(name) { return { data: name.endsWith("result") ? current : approved }; } };
    await assert.rejects(decidePurchaseProposal(client, draft, "approved"), /verificar/);
  }
  for (const state of ["modified", "deleted"]) {
    const client = { async rpc(name) { return { data: name.endsWith("result") ? { ...approved, state } : approved }; } };
    assert.equal((await decidePurchaseProposal(client, draft, "approved")).state, state);
  }
  const changed = { ...draft, revision: 3, status: "review_required" };
  const client = { async rpc(name) { assert.equal(name, "reminder_dot_purchase_decide"); return { data: changed }; } };
  assert.deepEqual(await decidePurchaseProposal(client, draft, "approved"), changed);
});

test("el resumen de Dot no ofrece aprobación y el de Erick solo ofrece un botón de confirmación", () => {
  const render = (proposal, onDecision) => renderToStaticMarkup(createElement(DotPurchaseSummary, { proposal, onDecision }));
  assert.doesNotMatch(render(draft), /Confirmar movimiento/);
  assert.equal(render(draft, () => {}).match(/Confirmar movimiento/g).length, 1);
  assert.doesNotMatch(render(approved, () => {}), /Confirmar movimiento/);
  const duplicate = { ...draft, preview: { ...draft.preview, duplicates: [{ id: "A", title: "Caso", description: "Compra" }] } };
  assert.match(render(duplicate, () => {}), /disabled=""[^>]*>Confirmar movimiento/);
});
