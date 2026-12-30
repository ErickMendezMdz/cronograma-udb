import type {
  CreditCard,
  InstallmentCoverage,
  InstallmentRow,
  NewPaymentInput,
  ParticipantBalance,
  SharedCase,
  SharedParticipant,
  SharedPurchase,
} from "@/features/recordatorios/types";

export function usesDistributedPayment(input: NewPaymentInput, sharedCase?: SharedCase) {
  return input.route === "direct_card"
    || !!sharedCase?.managed?.some(item => item.participant_id === input.participantId);
}

export function localDateValue(date = new Date()) {
  const year = date.getFullYear();
  const month = String(date.getMonth() + 1).padStart(2, "0");
  const day = String(date.getDate()).padStart(2, "0");
  return `${year}-${month}-${day}`;
}

function makeDate(year: number, monthIndex: number, day: number) {
  const lastDay = new Date(year, monthIndex + 1, 0).getDate();
  return new Date(year, monthIndex, Math.min(day, lastDay));
}

export function nextPayOpportunities(value: string): [string, string] {
  const purchase = new Date(`${value}T12:00:00`);
  const year = purchase.getFullYear();
  const month = purchase.getMonth();
  const candidates = [
    makeDate(year, month, 15),
    makeDate(year, month, 30),
    makeDate(year, month + 1, 15),
    makeDate(year, month + 1, 30),
    makeDate(year, month + 2, 15),
  ].filter((candidate) => candidate.getTime() > purchase.getTime());

  return [localDateValue(candidates[0]), localDateValue(candidates[1])];
}

export function formatMoney(value: number) {
  return new Intl.NumberFormat("es-SV", {
    style: "currency",
    currency: "USD",
  }).format(value);
}

export function formatDate(value: string | null) {
  if (!value) return "—";
  return new Date(`${value}T12:00:00`).toLocaleDateString("es-SV", {
    day: "numeric",
    month: "short",
    year: "numeric",
  });
}

export function estimatedCardDates(purchaseDate: string, card?: CreditCard) {
  if (!card) return null;
  const purchase = new Date(`${purchaseDate}T12:00:00`);
  const cutMonth = purchase.getDate() <= card.cutDay
    ? purchase.getMonth()
    : purchase.getMonth() + 1;
  const cut = makeDate(purchase.getFullYear(), cutMonth, card.cutDay);
  const dueMonth = card.dueDay > card.cutDay ? cutMonth : cutMonth + 1;
  const due = makeDate(purchase.getFullYear(), dueMonth, card.dueDay);
  return { cutDate: localDateValue(cut), dueDate: localDateValue(due) };
}

export function splitAmount(amount: number, participants: SharedParticipant[]) {
  const totalCents = Math.round(amount * 100);
  const equalShareCents = Math.ceil(totalCents / participants.length);

  return participants.map((participant) => ({
    participantId: participant.id,
    amount: equalShareCents / 100,
  }));
}

function installmentCents(totalCents: number, count: number, index: number) {
  const base = Math.floor(totalCents / count);
  return base + (index < totalCents - base * count ? 1 : 0);
}

export function addMonths(value: string, months: number) {
  const source = new Date(`${value}T12:00:00`);
  return localDateValue(makeDate(source.getFullYear(), source.getMonth() + months, source.getDate()));
}

export function getInstallments(sharedCase: SharedCase): InstallmentRow[] {
  const adjustments = new Map((sharedCase.coverage ?? []).filter(row => row.rounding_cents).map(row => [
    `${row.purchase_id}/${row.participant_id}/${row.installment_number}`, Number(row.rounding_cents),
  ]));
  return sharedCase.purchases.flatMap((purchase) => {
    const count = Math.max(1, purchase.installmentCount);
    return Array.from({ length: count }, (_, index) => {
      let adjustment = 0;
      const participantAmounts = Object.fromEntries(purchase.shares.map(share => {
        const delta = adjustments.get(`${purchase.id}/${share.participantId}/${index + 1}`) ?? 0;
        adjustment += delta;
        return [share.participantId, (installmentCents(Math.round(share.amount * 100), count, index) + delta) / 100];
      }));
      return {
        purchaseId: purchase.id,
        purchaseDescription: purchase.description,
        cardId: purchase.cardId,
        number: index + 1,
        total: (installmentCents(Math.round(purchase.amount * 100), count, index) + adjustment) / 100,
        dueDate: addMonths(purchase.firstInstallmentDate ?? purchase.purchaseDate, index),
        participantAmounts,
      };
    });
  }).sort((a, b) => a.dueDate.localeCompare(b.dueDate));
}

export function getInstallmentCoverage(sharedCase: SharedCase): InstallmentCoverage[] {
  const received = new Map(sharedCase.participants.map((participant) => [participant.id, 0]));
  const paymentParticipants = new Map(sharedCase.payments.map((payment) => [payment.id, payment.participantId]));
  const cardPaid = new Map<string, Map<string, number>>();

  for (const payment of sharedCase.payments) {
    const previous = received.get(payment.participantId) ?? 0;
    received.set(payment.participantId, previous + Math.round(payment.amount * 100));
  }

  for (const allocation of sharedCase.allocations) {
    const participantId = paymentParticipants.get(allocation.paymentId);
    if (allocation.destinationType !== "card" || !allocation.cardId || !participantId) continue;
    const cardBalance = cardPaid.get(allocation.cardId) ?? new Map<string, number>();
    const previous = cardBalance.get(participantId) ?? 0;
    cardBalance.set(participantId, previous + Math.round(allocation.amount * 100));
    cardPaid.set(allocation.cardId, cardBalance);
  }

  const explicit = new Map((sharedCase.coverage ?? []).map((item) => [
    `${item.purchase_id}/${item.participant_id}/${item.installment_number}`, item
  ]));
  for (const item of sharedCase.coverage ?? []) {
    received.set(item.participant_id, Math.max(0, (received.get(item.participant_id) ?? 0) - Number(item.historical_received_cents)));
    const card = sharedCase.purchases.find((purchase) => purchase.id === item.purchase_id)?.cardId;
    const balance = card ? cardPaid.get(card) : undefined;
    if (balance) balance.set(item.participant_id, Math.max(0, (balance.get(item.participant_id) ?? 0) - Number(item.historical_card_cents)));
  }
  // getInstallments conserva el orden de entrada para vencimientos iguales.
  const rows = sharedCase.caseType === "shared" ? sharedCase.purchases.map((purchase) => ({
    purchaseId: purchase.id, purchaseDescription: purchase.description, cardId: purchase.cardId,
    number: 1, total: purchase.amount, dueDate: purchase.purchaseDate,
    participantAmounts: Object.fromEntries(splitAmount(purchase.amount, sharedCase.participants).map((share) => [share.participantId, share.amount])),
  })).sort((a,b) => a.dueDate.localeCompare(b.dueDate)) : getInstallments(sharedCase);
  return rows.map((row) => {
    const totalCents = Math.round(row.total * 100);
    const participantCoverage: InstallmentCoverage["participantCoverage"] = {};
    const cardBalance = cardPaid.get(row.cardId ?? "");
    let collectedCents = 0;
    let appliedToCardCents = 0;
    let cardSharesCovered = true;

    for (const participant of sharedCase.participants) {
      const dueCents = Math.round((row.participantAmounts[participant.id] ?? 0) * 100);
      const available = received.get(participant.id) ?? 0;
      const stored = explicit.get(`${row.purchaseId}/${participant.id}/${row.number}`);
      const explicitReceived = Number(stored?.received_cents ?? 0);
      const legacyReceived = Math.min(available, Math.max(0, dueCents - explicitReceived));
      const receivedCents = Math.min(dueCents, explicitReceived + legacyReceived);
      received.set(participant.id, available - legacyReceived);

      const availableToCard = cardBalance?.get(participant.id) ?? 0;
      const explicitCard = Number(stored?.card_cents ?? 0);
      const legacyCard = Math.min(availableToCard, Math.max(0, dueCents - explicitCard));
      const cardPaidCents = Math.min(dueCents, explicitCard + legacyCard);
      cardBalance?.set(participant.id, availableToCard - legacyCard);

      const pendingToCardCents = dueCents - cardPaidCents;
      participantCoverage[participant.id] = {
        dueCents,
        receivedCents,
        pendingCents: dueCents - receivedCents,
        cardPaidCents,
        pendingToCardCents,
      };
      collectedCents += receivedCents;
      appliedToCardCents += cardPaidCents;
      if (pendingToCardCents > 0) cardSharesCovered = false;
    }

    return {
      ...row,
      totalCents,
      collectedCents,
      // El calendario limita A TC al total nominal; las partes conservan su cobertura real.
      paidToCardCents: Math.min(appliedToCardCents, totalCents),
      cardSharesCovered,
      participantCoverage,
    };
  });
}

export function purchaseOpportunities(purchase: SharedPurchase) {
  return purchase.opportunities ?? [purchase.firstOpportunity, purchase.secondOpportunity]
    .filter((date): date is string => Boolean(date));
}

export function getParticipantBalances(sharedCase: SharedCase, today = localDateValue()): ParticipantBalance[] {
  const installmentCoverage = getInstallmentCoverage(sharedCase);

  return [...sharedCase.participants]
    .sort((a, b) => Number(a.isOwner) - Number(b.isOwner))
    .map((participant) => {
    const assigned = sharedCase.purchases.reduce((sum, purchase) => sum + (
      sharedCase.caseType === "shared"
        ? Math.ceil(Math.round(purchase.amount * 100) / sharedCase.participants.length) / 100
        : purchase.shares.find((share) => share.participantId === participant.id)?.amount ?? 0
    ), 0);
    const paid = sharedCase.payments
      .filter((payment) => payment.participantId === participant.id)
      .reduce((sum, payment) => sum + payment.amount, 0) + (sharedCase.managed ?? []).filter((item) => item.participant_id === participant.id).reduce((sum, item) => sum + Number(item.paid_cents) / 100, 0);
    const pending = Math.max(0, assigned - paid);
    if (sharedCase.caseType === "shared") {
      const pendingPurchases = sharedCase.purchases.filter((purchase) =>
        (installmentCoverage.find((row) => row.purchaseId === purchase.id)?.participantCoverage[participant.id].pendingCents ?? 0) > 0);
      const calendars = pendingPurchases.map(purchaseOpportunities);
      const upcomingDates = [...new Set(calendars.flat().filter((date) => date >= today))].sort();
      const overdueDate = calendars.map((dates) => dates.at(-1))
        .filter((date): date is string => Boolean(date && date < today)).sort().at(-1) ?? null;
      const status = pending <= 0.005 ? "paid" : overdueDate ? "overdue" : paid > 0 ? "partial" : "pending";
      return { ...participant, assigned, paid, pending, status, upcomingDates, overdueDate };
    }
    const pendingInstallments = installmentCoverage.filter((installment) =>
      installment.participantCoverage[participant.id].pendingCents > 0
    );
    const opportunities = pendingInstallments.map((item) => item.dueDate);
    const futureOpportunities = [...new Set(opportunities.filter((date) => date >= today))];
    const hasOverdueAmount = pendingInstallments.some((item) => item.dueDate < today);

    let status: ParticipantBalance["status"] = "pending";
    if (pending <= 0.005) status = "paid";
    else if (hasOverdueAmount) status = "overdue";
    else if (paid > 0) status = "partial";

    return {
      ...participant,
      assigned,
      paid,
      pending,
      status,
      upcomingDates: futureOpportunities,
      overdueDate: hasOverdueAmount ? pendingInstallments[0].dueDate : null,
    };
    });
}

export function caseTotals(sharedCase: SharedCase) {
  const balances = getParticipantBalances(sharedCase);
  const collectable = balances.reduce(
    (sum, balance) => sum + balance.assigned,
    0
  );
  const received = balances.reduce(
    (sum, balance) => sum + balance.paid,
    0
  );
  const managed = sharedCase.managed ?? [];
  const allocated = sharedCase.allocations.reduce(
    (sum, allocation) => sum + allocation.amount,
    0
  ) + managed.reduce((sum,item) => sum + (Number(item.payment_card_cents) + Number(item.recovered_cents)) / 100, 0);
  const cardPaid = sharedCase.allocations
    .filter((allocation) => allocation.destinationType === "card")
    .reduce((sum, allocation) => sum + allocation.amount, 0) + managed.reduce((sum,item) => sum + Number(item.card_cents) / 100, 0);
  const assignedTotal = balances.reduce(
    (sum, balance) => sum + balance.assigned,
    0
  );
  const purchaseTotal = sharedCase.purchases.reduce(
    (sum, purchase) => sum + purchase.amount,
    0
  );
  return {
    purchaseTotal,
    roundingAdjustment: Math.max(0, assignedTotal - purchaseTotal),
    collectable,
    received,
    pending: balances.reduce((sum, balance) => sum + Math.round(balance.pending * 100), 0) / 100,
    cardPaid,
    unallocated: Math.max(0, received - allocated),
  };
}
