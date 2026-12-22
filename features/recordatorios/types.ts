export type ReminderSection = "loans" | "cards";

export type CreditCard = {
  id: string;
  name: string;
  bank: string;
  cutDay: number;
  dueDay: number;
  active: boolean;
};

export type SavingsAccount = {
  id: string;
  name: string;
  bank: string;
  accountType: "savings" | "checking" | "wallet" | "other";
  active: boolean;
};

export type SharedParticipant = {
  id: string;
  name: string;
  isOwner: boolean;
};

export type PurchaseShare = {
  id: string;
  participantId: string;
  amount: number;
};

export type SharedPurchase = {
  id: string;
  description: string;
  purchaseDate: string;
  amount: number;
  firstOpportunity: string;
  secondOpportunity: string;
  cardId: string | null;
  installmentCount: number;
  firstInstallmentDate: string;
  shares: PurchaseShare[];
};

export type SharedPayment = {
  id: string;
  participantId: string;
  amount: number;
  paidAt: string;
  method: string;
  route: "account" | "direct_card";
  accountId: string | null;
  cardId: string | null;
  notes: string;
};

export type FundAllocation = {
  id: string;
  paymentId: string;
  amount: number;
  allocatedAt: string;
  destinationType: "card" | "savings" | "other";
  cardId: string | null;
  accountId: string | null;
  notes: string;
};

export type FinancialCoverage = {
  case_id: string; purchase_id: string; participant_id: string; installment_number: number;
  received_cents: number; historical_received_cents: number; card_cents: number; historical_card_cents: number;
};
export type ManagedBalance = {
  case_id: string; participant_id: string; paid_cents: number; card_cents: number;
  payment_card_cents: number; recovered_cents: number;
};
export type FinancialIssue = { case_id: string; participant_id: string; source_id: string; reason: string };

export type SharedCase = {
  id: string;
  caseType: "shared" | "installment";
  title: string;
  notes: string;
  status: "active" | "closed";
  createdAt: string;
  participants: SharedParticipant[];
  purchases: SharedPurchase[];
  payments: SharedPayment[];
  allocations: FundAllocation[];
  coverage?: FinancialCoverage[];
  managed?: ManagedBalance[];
  financialIssues?: FinancialIssue[];
};

export type ParticipantBalance = SharedParticipant & {
  assigned: number;
  paid: number;
  pending: number;
  status: "pending" | "partial" | "paid" | "overdue";
  firstOpportunity: string | null;
  secondOpportunity: string | null;
};

export type NewCaseInput = {
  caseType?: "shared" | "installment";
  title: string;
  notes: string;
  participantNames: string[];
  participantAmounts?: number[];
  purchase: NewPurchaseInput;
};

export type NewPurchaseInput = {
  description: string;
  purchaseDate: string;
  amount: number;
  cardId: string | null;
  firstOpportunity: string;
  secondOpportunity: string;
  installmentCount?: number;
  firstInstallmentDate?: string;
  participantAmounts?: Record<string, number>;
};

export type NewPaymentInput = {
  caseId: string;
  participantId: string;
  amount: number;
  paidAt: string;
  method: string;
  route?: "account" | "direct_card";
  accountId?: string | null;
  cardId?: string | null;
  notes: string;
};

export type UpdatePaymentInput = NewPaymentInput;

export type InstallmentRow = {
  purchaseId: string;
  purchaseDescription: string;
  cardId: string | null;
  number: number;
  total: number;
  dueDate: string;
  participantAmounts: Record<string, number>;
};

export type InstallmentCoverage = InstallmentRow & {
  totalCents: number;
  collectedCents: number;
  paidToCardCents: number;
  cardSharesCovered: boolean;
  participantCoverage: Record<string, {
    dueCents: number;
    receivedCents: number;
    pendingCents: number;
    cardPaidCents: number;
    pendingToCardCents: number;
  }>;
};

export type NewAllocationInput = {
  caseId: string;
  paymentId: string;
  amount: number;
  allocatedAt: string;
  destinationType: "card" | "savings" | "other";
  cardId: string | null;
  accountId: string | null;
  notes: string;
};
