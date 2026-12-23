import type { SupabaseClient } from "@supabase/supabase-js";
import { assembleReminderData, type ReminderDataRows, type ReceiptRequest, type ReceiptPlan } from "@/features/recordatorios/services/remindersService";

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
  return rpc<{ proposal_id: string; status: string }>(client, p_spotify_targets.length ? "reminder_dot_submit_mixed" : "reminder_dot_submit",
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
