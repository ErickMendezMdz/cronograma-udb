import type { SupabaseClient } from "@supabase/supabase-js";
import { assembleReminderData, type ReminderDataRows, type ReceiptRequest, type ReceiptPlan } from "@/features/recordatorios/services/remindersService";

export type DotProposal = {
  id: string; reference: string; email_message_id: string | null; revision: number;
  status: "pending" | "approved" | "rejected" | "linked";
  request: ReceiptRequest; resolution_note: string | null; receipt_id: string | null;
};
export type DuplicateCandidate = { kind: "receipt" | "legacy"; id: string; payer: string; amount: number; date: string; linked: boolean };
export type DotReview = { proposal: DotProposal; preview: ReceiptPlan; duplicates: DuplicateCandidate[] };
export type DotApproval = { status: string; preview?: ReceiptPlan; duplicates?: DuplicateCandidate[]; receipt_id?: string };

async function rpc<T>(client: SupabaseClient, name: string, args: Record<string, unknown> = {}): Promise<T> {
  const { data, error } = await client.rpc(name, args);
  if (error) throw new Error(error.message);
  return data as T;
}

export async function loadDotObligations(client: SupabaseClient) {
  const rows = await rpc<ReminderDataRows>(client, "reminder_dot_snapshot");
  return assembleReminderData({ ...rows, cards: [], payments: [], allocations: [] });
}
export const submitDotProposal = (client: SupabaseClient, reference: string, email: string, request: ReceiptRequest) =>
  rpc<{ proposal_id: string; status: string }>(client, "reminder_dot_submit", { p_reference: reference, p_email_message_id: email || null, ...request });
export const listDotProposals = (client: SupabaseClient, offset: number) =>
  rpc<DotProposal[]>(client, "reminder_dot_list", { p_offset: offset });
export const reviewDotProposal = (client: SupabaseClient, proposal: DotProposal, request: ReceiptRequest) => {
  const { p_account_id: accountId, ...fields } = request;
  if (accountId !== proposal.request.p_account_id) throw new Error("La cuenta de la referencia no puede cambiar.");
  return rpc<DotReview>(client, "reminder_dot_review", { p_proposal_id: proposal.id, p_revision: proposal.revision, ...fields });
};
export const approveDotProposal = (client: SupabaseClient, review: DotReview, distinct: boolean) =>
  rpc<DotApproval>(client, "reminder_dot_approve", { p_proposal_id: review.proposal.id, p_revision: review.proposal.revision, p_expected_preview: review.preview, p_reviewed_duplicates: review.duplicates, p_distinct_deposit: distinct });
export const rejectDotProposal = (client: SupabaseClient, proposal: DotProposal, reason: string) =>
  rpc<DotProposal>(client, "reminder_dot_reject", { p_proposal_id: proposal.id, p_revision: proposal.revision, p_reason: reason });
export const linkDotProposal = (client: SupabaseClient, proposal: DotProposal, candidate: DuplicateCandidate) =>
  rpc<DotProposal>(client, "reminder_dot_link", { p_proposal_id: proposal.id, p_revision: proposal.revision, p_kind: candidate.kind, p_movement_id: candidate.id });
