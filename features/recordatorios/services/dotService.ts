import type { SupabaseClient } from "@supabase/supabase-js";
import type { NewPurchaseInput, RoundingAdjustment } from "@/features/recordatorios/types";
import { assembleReminderData, type DistributionTarget, type ReminderDataRows, type ReceiptRequest, type ReceiptPlan } from "@/features/recordatorios/services/remindersService";

export type SpotifyTarget = { member_id: string; billing_month: string; amount: number };
export type SpotifyPending = { member_id: string; name: string; billing_month: string; due_cents: number; paid_cents: number; pending_cents: number };
export type SpotifyApplication = { member_id: string; name?: string; billing_month: string; amount_cents: number; paid_before_cents: number; paid_after_cents: number; pending_after_cents?: number };
export type DotReceiptRequest = ReceiptRequest & { p_spotify_targets?: SpotifyTarget[] };
export type DotPlan = Omit<ReceiptPlan, "issues"> & { issues: (ReceiptPlan["issues"][number] & { member_id?: string; requested_month?: string; current_first_month?: string | null; excess_cents?: number })[]; deposit_cents?: number; spotify_cents?: number; spotify_applications?: SpotifyApplication[] };

export type DotProposal = {
  id: string; reference: string; email_message_id: string | null; revision: number;
  status: "pending" | "approved" | "rejected" | "linked";
  request: DotReceiptRequest; spotify_result?: SpotifyApplication[]; resolution_note: string | null; receipt_id: string | null;
};
export type DuplicateCandidate = { kind: "receipt" | "legacy" | "spotify"; id: string; payer: string; amount: number; date: string; linked: boolean };
export type DotReview = { proposal: DotProposal; preview: DotPlan; duplicates: DuplicateCandidate[] };
export type DotApproval = { status: string; preview?: DotPlan; duplicates?: DuplicateCandidate[]; receipt_id?: string | null; spotify_result?: SpotifyApplication[] };

async function rpc<T>(client: SupabaseClient, name: string, args: Record<string, unknown> = {}): Promise<T> {
  const { data, error } = await client.rpc(name, args);
  if (error) throw new Error(error.message);
  return data as T;
}

export async function loadDotObligations(client: SupabaseClient) {
  const rows = await rpc<ReminderDataRows>(client, "reminder_dot_snapshot");
  return assembleReminderData({ ...rows, cards: [], payments: [], allocations: [] });
}
export const loadDotSpotify = (client: SupabaseClient, reviewer = false) =>
  rpc<SpotifyPending[]>(client, reviewer ? "reminder_dot_spotify_review_snapshot" : "reminder_dot_spotify_snapshot");

export type DirectCard = { purchase_id: string; card_id: string; name: string };
export type DirectProposal = {
  id: string; revision: number; reference: string; amount: number; paid_at: string; payment_id: string | null;
  status: "pending" | "approved" | "rejected" | "review_required";
  reopen_history?: { revision: number; status: "rejected"; decided_at: string; reopened_at: string }[];
  preview: {
    title?: string; description?: string; participant?: string; card?: string; issue: string | null;
    purchases?: { title: string; description: string; participant: string; purchase_id: string; amount_cents: number }[];
    applications: ReceiptPlan["applications"];
    rounding?: RoundingAdjustment[];
    duplicates: { id: string; date: string; amount: number; route: string; same_reference: boolean }[];
  };
};

export const loadDotDirectCards = (client: SupabaseClient) =>
  rpc<DirectCard[]>(client, "reminder_dot_direct_cards");
export const listDirectProposals = (client: SupabaseClient, offset: number) =>
  rpc<DirectProposal[]>(client, "reminder_dot_direct_list", { p_offset: offset });
export const reopenDirectProposal = (client: SupabaseClient, proposal: DirectProposal) =>
  rpc<DirectProposal>(client, "reminder_dot_reopen_direct", {
    p_proposal_id: proposal.id, p_revision: proposal.revision, p_expected_preview: proposal.preview,
  });
export const reviewDirectRounding = (client: SupabaseClient, proposal: DirectProposal, purchaseId: string, source: number | null) =>
  rpc<DirectProposal>(client, "reminder_dot_review_rounding", {
    p_proposal_id: proposal.id, p_revision: proposal.revision, p_expected_preview: proposal.preview,
    p_purchase_id: purchaseId, p_source: source,
  });
export const decideDirectProposal = (client: SupabaseClient, proposal: DirectProposal, decision: "approved" | "rejected", distinct: boolean) =>
  rpc<DirectProposal>(client, "reminder_dot_direct_decide", {
    p_proposal_id: proposal.id, p_revision: proposal.revision, p_expected_preview: proposal.preview,
    p_decision: decision, p_distinct: distinct,
  });

export function parseCompactDeposit(text: string): { reference: string; email: string; request: DotReceiptRequest } {
  const value: unknown = JSON.parse(text);
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new Error("Ingresá un único depósito.");
  const { reference, email_message_id, ...request } = value as Record<string, unknown>;
  const keys = ["p_account_id","p_payer_name","p_amount","p_received_at","p_notes","p_targets","p_spotify_targets"];
  if (typeof reference !== "string" || !reference.trim() || (email_message_id !== undefined && typeof email_message_id !== "string") ||
    Object.keys(request).some(key => !keys.includes(key)) ||
    ["p_account_id","p_payer_name","p_received_at","p_notes"].some(key => typeof request[key] !== "string") ||
    typeof request.p_amount !== "number" || !Number.isFinite(request.p_amount) ||
    !Array.isArray(request.p_targets) || !Array.isArray(request.p_spotify_targets)) throw new Error("Depósito incompleto o formato inválido.");
  return { reference, email: (email_message_id as string | undefined) ?? "", request: request as DotReceiptRequest };
}
export function submitDotProposal(client: SupabaseClient, reference: string, email: string, request: DotReceiptRequest) {
  const { p_spotify_targets = [], ...receipt } = request;
  return rpc<{ proposal_id: string; status: DotProposal["status"] }>(client, p_spotify_targets.length ? "reminder_dot_submit_mixed" : "reminder_dot_submit",
    { p_reference: reference, p_email_message_id: email || null, ...receipt, ...(p_spotify_targets.length ? { p_spotify_targets } : {}) });
}
export const listDotProposals = (client: SupabaseClient, offset: number) =>
  rpc<DotProposal[]>(client, "reminder_dot_list", { p_offset: offset });
export const reviewDotProposal = (client: SupabaseClient, proposal: DotProposal, request: DotReceiptRequest) => {
  const { p_account_id: accountId, p_spotify_targets = [], ...fields } = request;
  if (accountId !== proposal.request.p_account_id) throw new Error("La cuenta de la referencia no puede cambiar.");
  return rpc<DotReview>(client, "reminder_dot_review_mixed", { p_proposal_id: proposal.id, p_revision: proposal.revision, ...fields, p_spotify_targets });
};
export const approveDotProposal = (client: SupabaseClient, review: DotReview, distinct: boolean) =>
  rpc<DotApproval>(client, "reminder_dot_approve_mixed", { p_proposal_id: review.proposal.id, p_revision: review.proposal.revision, p_expected_preview: review.preview, p_reviewed_duplicates: review.duplicates, p_distinct_deposit: distinct });
export const rejectDotProposal = (client: SupabaseClient, proposal: DotProposal, reason: string) =>
  rpc<DotProposal>(client, "reminder_dot_reject", { p_proposal_id: proposal.id, p_revision: proposal.revision, p_reason: reason });
export const linkDotProposal = (client: SupabaseClient, proposal: DotProposal, candidate: DuplicateCandidate) =>
  rpc<DotProposal>(client, "reminder_dot_link", { p_proposal_id: proposal.id, p_revision: proposal.revision, p_kind: candidate.kind, p_movement_id: candidate.id });

export type PurchaseCatalog = {
  cards: { id: string; name: string; cutDay: number; dueDay: number }[];
  cases: { id: string; title: string; caseType: "shared" | "installment"; participants: { id: string; name: string }[] }[];
};

export type PurchaseProposal = {
  id: string;
  requestId: string;
  revision: number;
  status: "pending" | "approved" | "rejected" | "review_required";
  state: "verified" | "modified" | "deleted" | null;
  caseId: string | null;
  purchaseId: string | null;
  createdAt: string;
  decidedAt: string | null;
  preview: {
    caseId: string | null;
    title: string;
    caseType: "shared" | "installment";
    card: PurchaseCatalog["cards"][number] | null;
    purchase: NewPurchaseInput;
    participants: { name: string; amount: number; pendingBefore: number; pendingAfter: number; credit: number }[];
    duplicates: { id: string; title: string; description: string }[];
  };
};

export const loadPurchaseCatalog = (client: SupabaseClient) =>
  rpc<PurchaseCatalog | null>(client, "reminder_dot_purchase_catalog");

export const listPurchaseProposals = (client: SupabaseClient, offset: number) =>
  rpc<PurchaseProposal[]>(client, "reminder_dot_purchase_list", { p_offset: offset });

export const getPurchaseProposal = (client: SupabaseClient, id: string) =>
  rpc<PurchaseProposal | null>(client, "reminder_dot_purchase_result", { p_proposal_id: id });

export async function submitCompactProposal(client: SupabaseClient, text: string) {
  const input = JSON.parse(text);
  if (input?.kind === "direct_card") {
    const multiple = "targets" in input;
    const ids = ["case_id", "purchase_id", "participant_id"] as const;
    const required = ["reference", "card_id", "paid_at", ...(multiple ? [] : ids)];
    const allowed = [...required, "amount", "kind", ...(multiple ? ["targets"] : [])];
    if (Object.keys(input).some(key => !allowed.includes(key))
      || required.some(key => typeof input[key] !== "string" || !input[key].trim())
      || !Number.isFinite(input.amount) || input.amount <= 0) {
      throw new Error("Indicá la referencia, el caso, la compra, el responsable, la tarjeta, la fecha y el monto del pago directo.");
    }
    const fields = { p_reference: input.reference, p_card_id: input.card_id, p_paid_at: input.paid_at, p_amount: input.amount };
    if (multiple) {
      if (!Array.isArray(input.targets) || !input.targets.length || input.targets.length > 50
        || input.targets.some((target: DistributionTarget) => !target || typeof target !== "object"
          || Object.keys(target).some(key => ![...ids, "amount"].includes(key))
          || ids.some(key => typeof target[key] !== "string" || !target[key].trim())
          || !Number.isFinite(target.amount) || target.amount <= 0)) {
        throw new Error("Indicá un caso, una compra, un responsable y un importe por destino.");
      }
      const total = input.targets.reduce((sum: number, target: DistributionTarget) => sum + Math.round(target.amount * 100), 0);
      if (total !== Math.round(input.amount * 100)) throw new Error("El reparto debe sumar el total transferido.");
    }
    const result = await rpc<{ proposal_id: string; status: DotProposal["status"]; applications: ReceiptPlan["applications"] }>(
      client, multiple ? "reminder_dot_submit_direct_multi" : "reminder_dot_submit_direct",
      multiple ? { ...fields, p_targets: input.targets } : {
        ...fields, p_case_id: input.case_id, p_purchase_id: input.purchase_id, p_participant_id: input.participant_id,
      });
    return { kind: "direct_card" as const, result };
  }
  if (input?.kind !== "purchase") {
    const deposit = parseCompactDeposit(text);
    const result = await submitDotProposal(client, deposit.reference, deposit.email, deposit.request);
    return { kind: "deposit" as const, result };
  }
  const { requestId, revision, purchase } = input;
  if (Object.keys(input).some((key) => !["kind", "requestId", "revision", "purchase"].includes(key))
    || typeof requestId !== "string" || !requestId.trim()
    || (revision !== undefined && (!Number.isInteger(revision) || revision < 1))
    || !purchase || typeof purchase !== "object" || Array.isArray(purchase)) {
    throw new Error("Indicá una clave de solicitud, una compra y, para corregir, su revisión vigente.");
  }
  const result = await rpc<PurchaseProposal>(client, "reminder_dot_purchase_submit", {
    p_request_id: requestId, p_request: purchase, p_revision: revision ?? null,
  });
  return { kind: "purchase" as const, result };
}

export async function decidePurchaseProposal(
  client: SupabaseClient, proposal: PurchaseProposal, decision: "approved" | "rejected", distinct = false,
) {
  const result = await rpc<PurchaseProposal>(client, "reminder_dot_purchase_decide", {
    p_proposal_id: proposal.id, p_revision: proposal.revision, p_expected_preview: proposal.preview,
    p_decision: decision, p_distinct: distinct,
  });
  if (result.status === "review_required" || decision === "rejected") return result;
  const current = await getPurchaseProposal(client, proposal.id);
  if (!current || current.id !== proposal.id || current.revision !== proposal.revision
    || current.status !== "approved" || !current.purchaseId || current.purchaseId !== result.purchaseId
    || !current.caseId || current.caseId !== result.caseId || !current.state) {
    throw new Error("No se pudo verificar la compra. Consultá la misma propuesta antes de reintentar.");
  }
  return current;
}
