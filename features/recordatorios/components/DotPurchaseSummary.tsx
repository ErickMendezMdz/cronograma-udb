import { useState } from "react";
import { Button } from "@/components/ui/Button";
import type { PurchaseProposal } from "@/features/recordatorios/services/dotService";
import { formatMoney, formatDate, addMonths } from "@/features/recordatorios/utils";

const states = {
  pending: "Pendiente de Erick",
  review_required: "Cambió la propuesta. Revisá los datos actualizados.",
  rejected: "Rechazada",
  approved: "Aprobada",
  verified: "Compra vigente y verificada",
  modified: "Compra modificada después de la aprobación",
  deleted: "Compra eliminada después de la aprobación",
};

export function DotPurchaseSummary({ proposal, onDecision, busy }: {
  proposal: PurchaseProposal;
  onDecision?: (decision: "approved" | "rejected", distinct: boolean) => void;
  busy?: boolean;
}) {
  const [distinct, setDistinct] = useState(false);
  const { purchase, caseId, title, participants, card, duplicates, caseType } = proposal.preview;
  const pending = proposal.status === "pending" || proposal.status === "review_required";
  return <article className="space-y-2 rounded-xl bg-slate-950 p-3">
    <p className="font-semibold">{purchase.description} · {formatMoney(purchase.amount)} · {formatDate(purchase.purchaseDate)}</p>
    <p>{caseId ? "Caso existente" : "Nuevo caso"} · {title} · {caseType === "shared" ? "Compartida" : "Tasa cero"}</p>
    <p>{card?.name ?? "Sin tarjeta"} {card && "· Corte " + card.cutDay + " · Pago " + card.dueDay}</p>
    {purchase.calendar && <>
      {purchase.calendar.cutDate && <p>Corte estimado {formatDate(purchase.calendar.cutDate)} · Pago estimado {formatDate(purchase.calendar.dueDate)}</p>}
      <p>Oportunidades: {purchase.calendar.dates.map(formatDate).join(" · ")}</p>
    </>}
    {purchase.firstInstallmentDate && purchase.installmentCount && <p>
      {purchase.installmentCount} cuotas mensuales · Primera {formatDate(purchase.firstInstallmentDate)} · Última {formatDate(addMonths(purchase.firstInstallmentDate, purchase.installmentCount - 1))}
    </p>}
    {participants.map((person) => <p key={person.name} className="text-sm">
      {person.name} · {formatMoney(person.amount)}
      {caseId && " · Pendiente del caso " + formatMoney(person.pendingBefore) + " → " + formatMoney(person.pendingAfter)}
      {person.credit > 0 && " · Crédito previo " + formatMoney(person.credit)}
    </p>)}
    <p className="text-sm text-slate-300">{states[proposal.state ?? proposal.status]} · Revisión {proposal.revision}</p>
    <p className="break-all text-xs text-slate-400">Propuesta {proposal.id}{proposal.purchaseId && " · Compra " + proposal.purchaseId}</p>
    {pending && duplicates.length > 0 && <div className="space-y-1 text-sm text-amber-200">
      <p>Coincidencias por tarjeta, fecha e importe</p>
      {duplicates.map((item) => <p key={item.id}>{item.title} · {item.description}</p>)}
      {onDecision && <label className="flex gap-2">
        <input type="checkbox" checked={distinct} disabled={busy} onChange={(event) => setDistinct(event.target.checked)} />
        Es una compra distinta
      </label>}
    </div>}
    {pending && onDecision && <div className="flex flex-wrap gap-2">
      <Button disabled={busy || (duplicates.length > 0 && !distinct)}
        onClick={() => onDecision("approved", distinct)}>Confirmar movimiento</Button>
      <Button variant="secondary" disabled={busy} onClick={() => onDecision("rejected", false)}>Rechazar propuesta</Button>
    </div>}
  </article>;
}
