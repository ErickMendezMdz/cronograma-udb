import type { SupabaseClient } from "@supabase/supabase-js";
import type {
  CreditCard,
  FundAllocation,
  FinancialCoverage, ManagedBalance, FinancialIssue,
  NewAllocationInput,
  NewCaseInput,
  NewPaymentInput,
  NewPurchaseInput,
  PreviewOpportunities,
  UpdatePaymentInput,
  PurchaseShare,
  SavingsAccount,
  SharedCase,
  SharedParticipant,
  SharedPayment,
  SharedPurchase,
} from "@/features/recordatorios/types";

type Row = Record<string, unknown>;

const asNumber = (value: unknown) => Number(value ?? 0);

export async function loadReminderData(
  supabase: SupabaseClient,
  ownerId: string,
  includeFinancial = true,
  historyCaseId: string | null = null,
) {
  const paymentQuery = supabase.from("reminder_shared_payments").select("*").eq("owner_id", ownerId);
  const allocationQuery = supabase.from("reminder_fund_allocations").select("*").eq("owner_id", ownerId);
  if (includeFinancial) {
    paymentQuery.is("operation_id", null).eq("case_id", historyCaseId ?? "00000000-0000-0000-0000-000000000000");
    allocationQuery.is("operation_id", null).eq("case_id", historyCaseId ?? "00000000-0000-0000-0000-000000000000");
  }
  const [cardsResult, accountsResult, casesResult, participantsResult, purchasesResult, sharesResult, paymentsResult, allocationsResult, financialResult] =
    await Promise.all([
      supabase.from("reminder_credit_cards").select("*").eq("owner_id", ownerId).order("name"),
      supabase.from("reminder_savings_accounts").select("*").eq("owner_id", ownerId).order("name"),
      supabase.from("reminder_shared_cases").select("*").eq("owner_id", ownerId).order("created_at", { ascending: false }),
      supabase.from("reminder_case_participants").select("*").eq("owner_id", ownerId).order("display_order"),
      supabase.from("reminder_shared_purchases").select("*").eq("owner_id", ownerId).order("purchase_date", { ascending: false }),
      supabase.from("reminder_purchase_shares").select("*").eq("owner_id", ownerId),
      !includeFinancial || historyCaseId ? paymentQuery.order("paid_at", { ascending: false }) : Promise.resolve({ data: [], error: null }),
      !includeFinancial || historyCaseId ? allocationQuery.order("allocated_at", { ascending: false }) : Promise.resolve({ data: [], error: null }),
      includeFinancial ? supabase.rpc("reminder_financial_snapshot", { p_owner_id: ownerId }) : Promise.resolve({ data: null, error: null }),
    ]);

  const error = [cardsResult, accountsResult, casesResult, participantsResult, purchasesResult, sharesResult, paymentsResult, allocationsResult, financialResult]
    .find((result) => result.error)?.error;
  if (error) return { data: null, error };

  return { data: assembleReminderData({
    cards: cardsResult.data, accounts: accountsResult.data, cases: casesResult.data,
    participants: participantsResult.data, purchases: purchasesResult.data, shares: sharesResult.data,
    payments: paymentsResult.data, allocations: allocationsResult.data, financial: financialResult.data,
  }, includeFinancial, historyCaseId), error: null };
}

export type ReminderDataRows = {
  cards: Row[] | null; accounts: Row[] | null; cases: Row[] | null; participants: Row[] | null;
  purchases: Row[] | null; shares: Row[] | null; payments: Row[] | null; allocations: Row[] | null;
  financial: { legacy_paid?: Row[]; legacy_destinations?: Row[]; coverage?: FinancialCoverage[];
    managed?: ManagedBalance[]; issues?: FinancialIssue[] } | null;
};

export function assembleReminderData(rows: ReminderDataRows, includeFinancial = true, historyCaseId: string | null = null) {
  const cards: CreditCard[] = ((rows.cards ?? []) as Row[]).map((row) => ({
    id: String(row.id),
    name: String(row.name),
    bank: String(row.bank ?? ""),
    cutDay: asNumber(row.cut_day),
    dueDay: asNumber(row.due_day),
    active: Boolean(row.active),
  }));
  const accounts: SavingsAccount[] = ((rows.accounts ?? []) as Row[]).map((row) => ({
    id: String(row.id),
    name: String(row.name),
    bank: String(row.bank ?? ""),
    accountType: (row.account_type ?? "savings") as SavingsAccount["accountType"],
    active: Boolean(row.active),
  }));
  const participants: Array<SharedParticipant & { caseId: string }> = ((rows.participants ?? []) as Row[]).map((row) => ({
    id: String(row.id),
    caseId: String(row.case_id),
    name: String(row.name),
    isOwner: Boolean(row.is_owner),
  }));
  const shares: Array<PurchaseShare & { purchaseId: string }> = ((rows.shares ?? []) as Row[]).map((row) => ({
    id: String(row.id),
    purchaseId: String(row.purchase_id),
    participantId: String(row.participant_id),
    amount: asNumber(row.amount),
  }));
  const purchases: Array<SharedPurchase & { caseId: string }> = ((rows.purchases ?? []) as Row[]).map((row) => ({
    id: String(row.id),
    caseId: String(row.case_id),
    description: String(row.description),
    purchaseDate: String(row.purchase_date),
    amount: asNumber(row.amount),
    firstOpportunity: row.first_opportunity ? String(row.first_opportunity) : null,
    secondOpportunity: row.second_opportunity ? String(row.second_opportunity) : null,
    opportunities: Array.isArray(row.opportunities) ? row.opportunities.map(String) : null,
    estimatedCutDate: row.estimated_cut_date ? String(row.estimated_cut_date) : null,
    estimatedDueDate: row.estimated_due_date ? String(row.estimated_due_date) : null,
    calendarVersion: asNumber(row.calendar_version),
    cardId: row.card_id ? String(row.card_id) : null,
    installmentCount: Math.max(1, asNumber(row.installment_count) || 1),
    firstInstallmentDate: row.first_installment_date ? String(row.first_installment_date) : null,
    shares: shares.filter((share) => share.purchaseId === String(row.id)),
  }));
  const payments: Array<SharedPayment & { caseId: string }> = ((rows.payments ?? []) as Row[]).filter((row) => !includeFinancial || !row.operation_id).map((row) => ({
    id: String(row.id),
    caseId: String(row.case_id),
    participantId: String(row.participant_id),
    amount: asNumber(row.amount),
    paidAt: String(row.paid_at),
    method: String(row.method ?? "Transferencia"),
    route: (row.route ?? "account") as SharedPayment["route"],
    accountId: row.account_id ? String(row.account_id) : null,
    cardId: row.card_id ? String(row.card_id) : null,
    notes: String(row.notes ?? ""),
  }));
  const allocations: Array<FundAllocation & { caseId: string }> = ((rows.allocations ?? []) as Row[]).filter((row) => !includeFinancial || !row.operation_id).map((row) => ({
    id: String(row.id),
    caseId: String(row.case_id),
    paymentId: String(row.payment_id),
    amount: asNumber(row.amount),
    allocatedAt: String(row.allocated_at),
    destinationType: row.destination_type as FundAllocation["destinationType"],
    cardId: row.card_id ? String(row.card_id) : null,
    accountId: row.account_id ? String(row.account_id) : null,
    notes: String(row.notes ?? ""),
  }));
  // The portal only fetches individual legacy movements when a case is opened.
  // Other cases use grouped legacy amounts for the existing balance calculation.
  if (includeFinancial) {
    for (const row of (rows.financial?.legacy_paid ?? []) as Row[]) {
      if (row.case_id === historyCaseId) continue;
      payments.push({ id: `summary-${row.case_id}-${row.participant_id}`, caseId: String(row.case_id),
        participantId: String(row.participant_id), amount: asNumber(row.amount), paidAt: "", method: "", route: "account", accountId: null, cardId: null, notes: "" });
    }
    for (const [index, row] of ((rows.financial?.legacy_destinations ?? []) as Row[]).entries()) {
      if (row.case_id === historyCaseId) continue;
      allocations.push({ id: `summary-allocation-${index}`, caseId: String(row.case_id),
        paymentId: `summary-${row.case_id}-${row.participant_id}`, amount: asNumber(row.amount), allocatedAt: "",
        destinationType: row.destination_type as FundAllocation["destinationType"], cardId: row.card_id ? String(row.card_id) : null, accountId: null, notes: "" });
    }
  }
  const cases: SharedCase[] = ((rows.cases ?? []) as Row[]).map((row) => ({
    id: String(row.id),
    caseType: (row.case_type ?? "shared") as SharedCase["caseType"],
    title: String(row.title),
    notes: String(row.notes ?? ""),
    status: row.status as SharedCase["status"],
    createdAt: String(row.created_at),
    participants: participants.filter((item) => item.caseId === String(row.id)),
    purchases: purchases.filter((item) => item.caseId === String(row.id)),
    payments: payments.filter((item) => item.caseId === String(row.id)),
    allocations: allocations.filter((item) => item.caseId === String(row.id)),
    coverage: (rows.financial?.coverage ?? []).filter((item: FinancialCoverage) => item.case_id === String(row.id)),
    managed: (rows.financial?.managed ?? []).filter((item: ManagedBalance) => item.case_id === String(row.id)),
    financialIssues: (rows.financial?.issues ?? []).filter((item: FinancialIssue) => item.case_id === String(row.id)),
  }));

  return { cards, accounts, cases };
}

export async function previewOpportunities(
  supabase: SupabaseClient,
  ...[purchaseDate, cardId, purchaseId, bankDates]: Parameters<PreviewOpportunities>
): ReturnType<PreviewOpportunities> {
  const { data, error } = await supabase.rpc("reminder_preview_opportunities", {
    p_purchase_date: purchaseDate,
    p_card_id: cardId,
    p_purchase_id: purchaseId ?? null,
    p_cut_date: bankDates?.cutDate ?? null,
    p_due_date: bankDates?.dueDate ?? null,
  });
  if (error) throw new Error(error.message);
  return data;
}

async function manageSetup(supabase: SupabaseClient, ownerId: string, action: string, data: object) {
  return supabase.rpc("reminder_manage_setup", { p_owner_id: ownerId, p_action: action, p_data: data });
}

export function createCard(supabase: SupabaseClient, ownerId: string, input: Omit<CreditCard, "id" | "active">) {
  return manageSetup(supabase, ownerId, "create_card", input);
}
export function createAccount(supabase: SupabaseClient, ownerId: string, input: Omit<SavingsAccount, "id" | "active">) {
  return manageSetup(supabase, ownerId, "create_account", input);
}
export function updateAccount(supabase: SupabaseClient, ownerId: string, accountId: string, input: Omit<SavingsAccount, "id" | "active">) {
  return manageSetup(supabase, ownerId, "update_account", { ...input, id: accountId });
}
export function deleteAccount(supabase: SupabaseClient, ownerId: string, accountId: string) {
  return manageSetup(supabase, ownerId, "delete_account", { id: accountId });
}
export function deleteCard(supabase: SupabaseClient, ownerId: string, cardId: string) {
  return manageSetup(supabase, ownerId, "delete_card", { id: cardId });
}
export function updateCard(supabase: SupabaseClient, ownerId: string, cardId: string, input: Omit<CreditCard, "id" | "active">) {
  return manageSetup(supabase, ownerId, "update_card", { ...input, id: cardId });
}
export function createSharedCase(supabase: SupabaseClient, ownerId: string, input: NewCaseInput) {
  return manageSetup(supabase, ownerId, "create_case", input);
}
export function addPurchase(supabase: SupabaseClient, ownerId: string, sharedCase: SharedCase, input: NewPurchaseInput) {
  return manageSetup(supabase, ownerId, "add_purchase", { caseId: sharedCase.id, purchase: input });
}

type FinancialOperationStorage = Pick<Storage, "getItem" | "setItem" | "removeItem">;

function paymentRequest(ownerId: string, input: NewPaymentInput) {
  const route = input.route ?? "account";
  return {
    p_owner_id: ownerId,
    p_case_id: input.caseId,
    p_participant_id: input.participantId,
    p_amount: input.amount,
    p_paid_at: input.paidAt,
    p_method: input.method.trim(),
    p_route: route,
    p_account_id: route === "account" ? input.accountId ?? null : null,
    p_card_id: route === "direct_card" ? input.cardId ?? null : null,
    p_notes: input.notes.trim(),
  };
}

async function confirmFinancialOperation(
  supabase: SupabaseClient,
  ownerId: string,
  action: string,
  rpc: string,
  request: Record<string, unknown>,
  storage: FinancialOperationStorage,
) {
  // La huella conserva la clave en la pestaña incluso si se pierde la respuesta o
  // se recarga la página. No se guardan los importes ni notas en sessionStorage.
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(JSON.stringify(request)));
  const fingerprint = Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
  const storageKey = `recordatorios:${action}:${ownerId}:${fingerprint}`;
  const operationId = storage.getItem(storageKey) ?? crypto.randomUUID();
  storage.setItem(storageKey, operationId);

  const result = await supabase.rpc(rpc, { ...request, p_operation_id: operationId });
  if (result.error) return result;
  const manual = action.startsWith("manual-");
  if (manual && result.data?.status && result.data.status !== "confirmed") return result;
  const resultId = action.endsWith("-allocation") ? "allocation_id" : "payment_id";
  if (!result.data || (manual ? result.data.status !== "confirmed" : typeof result.data[resultId] !== "string") ||
    (action.startsWith("delete-") && result.data.deleted !== true)) {
    return { ...result, error: { message: "No se pudo confirmar el resultado de la operación. Reintentá con los mismos datos." } };
  }
  // El servidor confirmó la operación. Si falla la limpieza local, la clave queda
  // conservada y un nuevo envío idéntico sigue siendo seguro.
  try { storage.removeItem(storageKey); } catch { /* La confirmación del servidor sigue siendo válida. */ }
  return result;
}

export async function createPayment(
  supabase: SupabaseClient,
  ownerId: string,
  input: NewPaymentInput,
  storage: FinancialOperationStorage = sessionStorage,
) {
  return confirmFinancialOperation(supabase, ownerId, "create-payment", "reminder_create_payment", paymentRequest(ownerId, input), storage);
}

export async function updatePayment(
  supabase: SupabaseClient,
  ownerId: string,
  paymentId: string,
  input: UpdatePaymentInput,
  storage: FinancialOperationStorage = sessionStorage,
) {
  return confirmFinancialOperation(supabase, ownerId, "update-payment", "reminder_update_payment",
    { ...paymentRequest(ownerId, input), p_payment_id: paymentId }, storage);
}

function allocationRequest(ownerId: string, input: NewAllocationInput) {
  return {
    p_owner_id: ownerId,
    p_case_id: input.caseId,
    p_payment_id: input.paymentId,
    p_amount: input.amount,
    p_allocated_at: input.allocatedAt,
    p_destination_type: input.destinationType,
    p_card_id: input.destinationType === "card" ? input.cardId : null,
    p_account_id: input.destinationType === "savings" ? input.accountId : null,
    p_notes: input.notes.trim(),
  };
}

export async function createAllocation(
  supabase: SupabaseClient,
  ownerId: string,
  input: NewAllocationInput,
  storage: FinancialOperationStorage = sessionStorage,
) {
  return confirmFinancialOperation(supabase, ownerId, "create-allocation", "reminder_create_allocation", allocationRequest(ownerId, input), storage);
}

export async function updateAllocation(
  supabase: SupabaseClient,
  ownerId: string,
  allocationId: string,
  input: NewAllocationInput,
  storage: FinancialOperationStorage = sessionStorage,
) {
  return confirmFinancialOperation(supabase, ownerId, "update-allocation", "reminder_update_allocation",
    { ...allocationRequest(ownerId, input), p_allocation_id: allocationId }, storage);
}

export function deleteSharedCase(supabase: SupabaseClient, ownerId: string, caseId: string) {
  return manageSetup(supabase, ownerId, "delete_case", { id: caseId });
}

export async function deletePayment(
  supabase: SupabaseClient,
  ownerId: string,
  paymentId: string,
  storage: FinancialOperationStorage = sessionStorage,
) {
  return confirmFinancialOperation(supabase, ownerId, "delete-payment", "reminder_delete_payment",
    { p_owner_id: ownerId, p_payment_id: paymentId }, storage);
}

export async function deleteAllocation(
  supabase: SupabaseClient,
  ownerId: string,
  allocationId: string,
  storage: FinancialOperationStorage = sessionStorage,
) {
  return confirmFinancialOperation(supabase, ownerId, "delete-allocation", "reminder_delete_allocation",
    { p_owner_id: ownerId, p_allocation_id: allocationId }, storage);
}

export function deletePurchase(supabase: SupabaseClient, ownerId: string, purchaseId: string) {
  return manageSetup(supabase, ownerId, "delete_purchase", { id: purchaseId });
}
export function updateSharedCase(supabase: SupabaseClient, ownerId: string, caseId: string, title: string, notes: string) {
  return manageSetup(supabase, ownerId, "update_case", { id: caseId, title, notes });
}
export function updatePurchase(supabase: SupabaseClient, ownerId: string, sharedCase: SharedCase, purchaseId: string, input: NewPurchaseInput) {
  return manageSetup(supabase, ownerId, "update_purchase", { id: purchaseId, caseId: sharedCase.id, purchase: input });
}
export function updateParticipantName(supabase: SupabaseClient, ownerId: string, participantId: string, name: string) {
  return manageSetup(supabase, ownerId, "update_participant", { id: participantId, name });
}
export function deleteParticipant(supabase: SupabaseClient, ownerId: string, participantId: string) {
  return manageSetup(supabase, ownerId, "delete_participant", { id: participantId });
}
export function closeCase(supabase: SupabaseClient, ownerId: string, caseId: string, closed: boolean) {
  return manageSetup(supabase, ownerId, "close_case", { id: caseId, closed });
}

export type DistributionTarget = { case_id: string; purchase_id: string; participant_id: string; amount: number };
export type ReceiptRequest = { p_account_id: string; p_payer_name: string; p_amount: number; p_received_at: string; p_notes: string; p_targets: DistributionTarget[] };
export type ReceiptPlan = {
  status: string; applied_cents: number; remaining_cents: number; recovered_cents: number; available_cents?: number;
  applications: { case_id: string; purchase_id: string; participant_id: string; installment_number: number; due_date: string; assigned_cents: number; amount_cents: number; covered_before_cents: number; pending_after_cents: number }[];
  issues: { reason: string; target?: { case_id: string; participant_id: string; purchase_id: string } }[];
};
export type ReceiptSummary = { id: string; payer_name: string; account_id: string; received_at: string; amount: number; assigned: number; recovered: number; card_paid: number };
export type ReceiptHistoryRow = { id: string; case_id: string; purchase_id: string; participant_id: string; installment_number: number; amount: number; recovered: number; card_paid: number; reversed_at: string | null; reversal_reason?: string | null; created_at: string; operation_id: string };
export function previewManual(supabase: SupabaseClient, ownerId: string, receiptId: string | null, input: ReceiptRequest) {
  return receiptId
    ? supabase.rpc("reminder_preview_distribution", { p_owner_id: ownerId, p_receipt_id: receiptId, p_targets: input.p_targets })
    : supabase.rpc("reminder_preview_receipt", { p_owner_id: ownerId, ...input });
}
export function confirmManual(supabase: SupabaseClient, ownerId: string, receiptId: string | null, input: ReceiptRequest, plan: ReceiptPlan, storage: FinancialOperationStorage = sessionStorage) {
  return confirmFinancialOperation(supabase, ownerId, receiptId ? "manual-distribution" : "manual-receipt",
    receiptId ? "reminder_confirm_distribution" : "reminder_confirm_receipt",
    { p_owner_id: ownerId, ...(receiptId ? { p_receipt_id: receiptId, p_targets: input.p_targets } : input), p_expected_preview: plan }, storage);
}
export function payManualCard(supabase: SupabaseClient, ownerId: string, input: Record<string, unknown>) {
  return confirmFinancialOperation(supabase, ownerId, "manual-card", "reminder_pay_card", { p_owner_id: ownerId, ...input }, sessionStorage);
}
export function reverseManual(supabase: SupabaseClient, ownerId: string, id: string, reason: string) {
  return confirmFinancialOperation(supabase, ownerId, "manual-reversal", "reminder_reverse_application",
    { p_owner_id: ownerId, p_application_id: id, p_reason: reason }, sessionStorage);
}
export function listReceipts(supabase: SupabaseClient, ownerId: string, offset: number) {
  return supabase.rpc("reminder_list_receipts", { p_owner_id: ownerId, p_offset: offset });
}
export function receiptHistory(supabase: SupabaseClient, ownerId: string, receiptId: string, offset: number) {
  return supabase.rpc("reminder_receipt_history", { p_owner_id: ownerId, p_receipt_id: receiptId, p_offset: offset });
}

export function directManualPayment(supabase: SupabaseClient, ownerId: string, input: Record<string, unknown>) {
  const rpc = input.p_expected_rounding ? "reminder_direct_rounding_payment" : "reminder_direct_participant_payment";
  return confirmFinancialOperation(supabase, ownerId, "manual-direct-payment", rpc, { p_owner_id: ownerId, ...input }, sessionStorage);
}
export type CardHistoryRow = { id: string; case_id: string; purchase_id: string; participant_id: string; installment_number: number; amount: number; source_type: string; allocated_at: string };
export function listCardHistory(supabase: SupabaseClient, ownerId: string, offset: number) {
  return supabase.rpc("reminder_card_history", { p_owner_id: ownerId, p_offset: offset });
}
