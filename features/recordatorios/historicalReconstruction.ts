import type { SharedCase } from "@/features/recordatorios/types";
import { getInstallmentCoverage, getInstallments, getParticipantBalances, splitAmount } from "@/features/recordatorios/utils";

type Obligation = {
  caseId: string;
  purchaseId: string;
  participantId: string;
  installmentNumber: number;
  dueDate: string;
  cardId: string | null;
  assignedCents: number;
  nominalCents: number;
};

type Application = Pick<Obligation, "caseId" | "purchaseId" | "participantId" | "installmentNumber"> & {
  paymentId: string;
  amountCents: number;
  origin: "historical_reconstructed";
};

type CardApplication = Application & {
  fundAllocationId: string;
  cardId: string;
  sourceType: "legacy";
};

type Coverage = Obligation & {
  receivedCents: number;
  pendingCents: number;
  cardPaidCents: number | null;
  pendingToCardCents: number | null;
  displayCardPaidCents: number | null;
};

type Source = { id: string; participantId: string; remainingCents: number };

const cents = (amount: number) => Math.round(amount * 100);
const targetKey = (target: Pick<Obligation, "caseId" | "purchaseId" | "participantId" | "installmentNumber">) =>
  `${target.caseId}/${target.purchaseId}/${target.participantId}/${target.installmentNumber}`;
const quotaKey = (target: Obligation) => `${target.caseId}/${target.purchaseId}/${target.installmentNumber}`;

function obligations(sharedCase: SharedCase): Obligation[] {
  if (sharedCase.caseType === "shared") {
    return [...sharedCase.purchases].sort((a, b) => a.purchaseDate.localeCompare(b.purchaseDate)).flatMap((purchase) =>
      splitAmount(purchase.amount, sharedCase.participants).map((share) => ({
        caseId: sharedCase.id, purchaseId: purchase.id, participantId: share.participantId,
        installmentNumber: 1, dueDate: purchase.purchaseDate, cardId: purchase.cardId,
        assignedCents: cents(share.amount), nominalCents: cents(purchase.amount),
      }))
    );
  }
  return getInstallments(sharedCase).flatMap((row) => sharedCase.participants.map((person) => ({
    caseId: sharedCase.id, purchaseId: row.purchaseId, participantId: person.id,
    installmentNumber: row.number, dueDate: row.dueDate, cardId: row.cardId,
    assignedCents: cents(row.participantAmounts[person.id] ?? 0), nominalCents: cents(row.total),
  })));
}

// La referencia de tasa cero es el cálculo que consume el calendario real.
// En compartidas solo existe cobertura agregada de TC; no hay referencia individual a cuota.
export function historicalCoverageReference(sharedCase: SharedCase): Coverage[] {
  if (sharedCase.caseType === "installment") {
    return getInstallmentCoverage(sharedCase).flatMap((row) => sharedCase.participants.map((person) => {
      const coverage = row.participantCoverage[person.id];
      return {
        caseId: sharedCase.id, purchaseId: row.purchaseId, participantId: person.id,
        installmentNumber: row.number, dueDate: row.dueDate, cardId: row.cardId,
        assignedCents: coverage.dueCents, nominalCents: row.totalCents,
        receivedCents: coverage.receivedCents, pendingCents: coverage.pendingCents,
        cardPaidCents: coverage.cardPaidCents, pendingToCardCents: coverage.pendingToCardCents,
        displayCardPaidCents: row.paidToCardCents,
      };
    }));
  }
  const remaining = new Map(getParticipantBalances(sharedCase).map((balance) => [balance.id, cents(balance.paid)]));
  return obligations(sharedCase).map((target) => {
    const available = remaining.get(target.participantId) ?? 0;
    const receivedCents = Math.min(available, target.assignedCents);
    remaining.set(target.participantId, available - receivedCents);
    return { ...target, receivedCents, pendingCents: target.assignedCents - receivedCents,
      cardPaidCents: null, pendingToCardCents: null, displayCardPaidCents: null };
  });
}

function consumeSources<T extends Source>(sources: T[], amount: number, consume: (source: T, applied: number) => void) {
  let remaining = amount;
  for (const source of sources) {
    if (remaining === 0) break;
    const applied = Math.min(source.remainingCents, remaining);
    if (applied === 0) continue;
    consume(source, applied);
    source.remainingCents -= applied;
    remaining -= applied;
  }
}

export function summarizeHistoricalApplications(targets: Obligation[], applications: Application[], cardApplications: CardApplication[]): Coverage[] {
  const received = new Map<string, number>();
  const cardPaid = new Map<string, number>();
  const keys = new Set(targets.map(targetKey));
  for (const application of applications) {
    const key = targetKey(application);
    if (!keys.has(key)) throw new Error(`Aplicación sin obligación: ${key}`);
    received.set(key, (received.get(key) ?? 0) + application.amountCents);
  }
  for (const application of cardApplications) {
    const key = targetKey(application);
    if (!keys.has(key)) throw new Error(`Cobertura TC sin obligación: ${key}`);
    cardPaid.set(key, (cardPaid.get(key) ?? 0) + application.amountCents);
  }
  const cardByQuota = new Map<string, number>();
  for (const target of targets) {
    const key = quotaKey(target);
    cardByQuota.set(key, (cardByQuota.get(key) ?? 0) + (cardPaid.get(targetKey(target)) ?? 0));
  }
  return targets.map((target) => {
    const receivedCents = received.get(targetKey(target)) ?? 0;
    const cardPaidCents = cardPaid.get(targetKey(target)) ?? 0;
    return { ...target, receivedCents, pendingCents: target.assignedCents - receivedCents,
      cardPaidCents, pendingToCardCents: target.assignedCents - cardPaidCents,
      displayCardPaidCents: Math.min(cardByQuota.get(quotaKey(target)) ?? 0, target.nominalCents) };
  });
}

export function compareHistoricalCoverage(reference: Coverage[], actual: Coverage[]) {
  const differences: Array<{ target: string; field: string; before: string | number | null; after: string | number | null; deltaCents: number | null }> = [];
  const byTarget = new Map(actual.map((row) => [targetKey(row), row]));
  const fields = ["dueDate", "cardId", "assignedCents", "nominalCents", "receivedCents", "pendingCents", "cardPaidCents", "pendingToCardCents", "displayCardPaidCents"] as const;
  for (const expected of reference) {
    const key = targetKey(expected);
    const candidate = byTarget.get(key);
    byTarget.delete(key);
    if (!candidate) {
      differences.push({ target: key, field: "obligation", before: "present", after: null, deltaCents: null });
      continue;
    }
    for (const field of fields) {
      const before = expected[field];
      const after = candidate[field];
      // Compartidas carece de una referencia histórica de tarjeta por obligación.
      if (before === null && field.endsWith("Cents")) continue;
      if (before !== after) differences.push({ target: key, field, before, after,
        deltaCents: typeof before === "number" && typeof after === "number" ? after - before : null });
    }
  }
  for (const key of byTarget.keys()) differences.push({ target: key, field: "obligation", before: null, after: "present", deltaCents: null });
  return differences;
}

// Reconstrucción de una fotografía de datos heredados. El orden de las compras debe ser
// el que recibió el portal; el orden de atribución a fuentes individuales es solo contable.
export function previewHistoricalReconstruction(sharedCase: SharedCase, purchaseOrderVerified: boolean) {
  const targets = obligations(sharedCase);
  const issues: Array<{ blocking: boolean; detail: string }> = [];
  const applications: Application[] = [];
  const cardApplications: CardApplication[] = [];
  const participants = new Set(sharedCase.participants.map((item) => item.id));
  const paymentById = new Map(sharedCase.payments.map((item) => [item.id, item]));
  const sources = [...sharedCase.payments].sort((a, b) => a.paidAt.localeCompare(b.paidAt) || a.id.localeCompare(b.id)).map((payment) => ({
    id: payment.id, participantId: payment.participantId, remainingCents: cents(payment.amount),
  }));
  const cardSources = [...sharedCase.allocations].filter((item) => item.destinationType === "card")
    .sort((a, b) => a.allocatedAt.localeCompare(b.allocatedAt) || a.id.localeCompare(b.id)).map((item) => ({
      id: item.id, paymentId: item.paymentId, participantId: paymentById.get(item.paymentId)?.participantId ?? "",
      cardId: item.cardId, remainingCents: cents(item.amount),
    }));

  for (const source of sources) {
    if (!participants.has(source.participantId) || !Number.isSafeInteger(source.remainingCents) || source.remainingCents <= 0) {
      issues.push({ blocking: true, detail: `Aporte incompatible: ${source.id}` });
    }
  }
  for (const allocation of sharedCase.allocations) {
    if (!paymentById.has(allocation.paymentId) || !Number.isSafeInteger(cents(allocation.amount)) || cents(allocation.amount) <= 0) {
      issues.push({ blocking: true, detail: `Destino incompatible: ${allocation.id}` });
    }
  }
  for (const target of targets) {
    if (!Number.isSafeInteger(target.assignedCents) || target.assignedCents < 0 || !Number.isSafeInteger(target.nominalCents) || target.nominalCents < 0) {
      issues.push({ blocking: true, detail: `Obligación incompatible: ${targetKey(target)}` });
    }
  }
  const invalidSources = issues.some((issue) => issue.blocking);
  const purchasesByDate = new Map<string, Set<string>>();
  for (const target of targets) {
    const coinciding = purchasesByDate.get(target.dueDate) ?? new Set<string>();
    coinciding.add(target.purchaseId);
    purchasesByDate.set(target.dueDate, coinciding);
  }
  for (const [date, ids] of purchasesByDate) {
    if (ids.size > 1) issues.push({ blocking: !purchaseOrderVerified, detail: `Vencimiento ${date}: ${[...ids].join(", ")} (orden ${purchaseOrderVerified ? "observado" : "no comprobado"})` });
  }
  if (sharedCase.caseType === "shared") issues.push({ blocking: false, detail: "Compra compartida: cobertura TC por obligación inferida; la vista histórica solo muestra montos por participante y tarjeta." });

  if (!invalidSources) {
    for (const target of targets) {
      const { caseId, purchaseId, participantId, installmentNumber } = target;
      const base = { caseId, purchaseId, participantId, installmentNumber, origin: "historical_reconstructed" as const };
      const paymentSources = sources.filter((source) => source.participantId === participantId);
      consumeSources(paymentSources, target.assignedCents, (source, amountCents) => {
        applications.push({ ...base, paymentId: source.id, amountCents });
      });
      const cardId = target.cardId;
      if (cardId) consumeSources(cardSources.filter((source) => source.participantId === participantId && source.cardId === cardId), target.assignedCents, (source, amountCents) => {
        cardApplications.push({ ...base, paymentId: source.paymentId, fundAllocationId: source.id, cardId, sourceType: "legacy", amountCents });
      });
    }
  }
  for (const application of [...applications, ...cardApplications]) {
    if (!sharedCase.purchases.find((purchase) => purchase.id === application.purchaseId)?.shares.some((share) => share.participantId === application.participantId)) {
      issues.push({ blocking: true, detail: `Falta responsabilidad para ${targetKey(application)}` });
    }
  }
  const credits = sources.map((source) => {
    const original = paymentById.get(source.id)!;
    const used = sharedCase.allocations.filter((item) => item.paymentId === source.id).reduce((sum, item) => sum + cents(item.amount), 0);
    const fundsPendingCents = cents(original.amount) - used;
    if (fundsPendingCents < 0) issues.push({ blocking: true, detail: `Aporte ${source.id} sobredestinado por ${-fundsPendingCents} centavos` });
    return { caseId: sharedCase.id, paymentId: source.id, participantId: source.participantId,
      creditPendingCents: source.remainingCents, fundsPendingCents };
  });
  const cardExcess = cardSources.map((source) => ({ caseId: sharedCase.id, fundAllocationId: source.id,
    paymentId: source.paymentId, participantId: source.participantId, cardId: source.cardId, excessCents: source.remainingCents }));
  for (const source of cardExcess) {
    if (!source.cardId && source.excessCents > 0) issues.push({ blocking: false, detail: `Destino TC sin tarjeta identificada: ${source.fundAllocationId}; cobertura no atribuida` });
  }
  const reference = historicalCoverageReference(sharedCase);
  const differences = compareHistoricalCoverage(reference, summarizeHistoricalApplications(targets, applications, cardApplications));
  return { targets, reference, applications, cardApplications, credits, cardExcess, issues, differences };
}
