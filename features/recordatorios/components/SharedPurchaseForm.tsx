"use client";

import { useEffect, useState, type ReactNode } from "react";
import { Button } from "@/components/ui/Button";
import type { CreditCard, NewPurchaseInput, PreviewOpportunities, PurchaseCalendar, SharedPurchase } from "@/features/recordatorios/types";
import { formatDate, localDateValue, purchaseOpportunities } from "@/features/recordatorios/utils";

type Props = {
  cards: CreditCard[];
  saving: boolean;
  preview: PreviewOpportunities;
  existing?: SharedPurchase;
  children?: ReactNode;
  onSave: (purchase: NewPurchaseInput) => Promise<boolean>;
  onCancel: () => void;
};

const field = "mt-1 w-full rounded-xl border border-slate-700 bg-slate-950 px-3 py-2 text-slate-100";
type BankDates = Pick<PurchaseCalendar, "cutDate" | "dueDate">;

export function SharedPurchaseForm({ cards, saving, preview, existing: original, children, onSave, onCancel }: Props) {
  // Una recarga del caso no debe sustituir un borrador ni su versión de partida.
  const [existing] = useState(original);
  const [description, setDescription] = useState(existing?.description ?? "");
  const [amount, setAmount] = useState(existing ? String(existing.amount) : "");
  const [purchaseDate, setPurchaseDate] = useState(existing?.purchaseDate ?? localDateValue());
  const [cardId, setCardId] = useState(existing?.cardId ?? null);
  const [bankDates, setBankDates] = useState<BankDates>();
  const [calendar, setCalendar] = useState<PurchaseCalendar | null>(null);
  const [protectedHistory, setProtectedHistory] = useState(false);
  const [error, setError] = useState("");
  const [edited, setEdited] = useState(false);

  useEffect(() => {
    if (!purchaseDate) return;
    let cancelled = false;
    preview(purchaseDate, cardId, existing?.id, bankDates).then((result) => {
      if (cancelled) return;
      setProtectedHistory(result.protected);
      if (existing && !edited) {
        setCalendar({
          dates: purchaseOpportunities(existing),
          cutDate: existing.estimatedCutDate ?? result.cutDate,
          dueDate: existing.estimatedDueDate ?? result.dueDate,
        });
      } else {
        setCalendar({ dates: result.dates, cutDate: result.cutDate, dueDate: result.dueDate, manualBankDates: !!bankDates });
      }
    }).catch((reason: Error) => {
      if (!cancelled) setError(reason.message);
    });
    return () => { cancelled = true; };
  }, [preview, purchaseDate, cardId, existing, bankDates, edited]);

  function recalculate(date: string, card: string | null, bank?: BankDates) {
    if ((calendar?.manualDates || calendar?.manualBankDates || (existing && !edited))
      && !window.confirm("¿Reemplazar las fechas actuales por las nuevas sugerencias?")) return;
    setPurchaseDate(date);
    setCardId(card);
    setBankDates(bank);
    setCalendar(null);
    setError("");
    setEdited(true);
  }

  function changeDates(dates: string[]) {
    if (!calendar) return;
    setCalendar({ ...calendar, dates, manualDates: true });
  }

  const dates = calendar?.dates ?? [];
  const validDates = dates.every((date) => date > purchaseDate && (!calendar?.dueDate || date <= calendar.dueDate))
    && new Set(dates).size === dates.length && (!cardId || dates.length > 0);
  const changed = !existing || edited || calendar?.manualDates;
  const separateChanges = protectedHistory && calendar?.manualDates && description.trim() !== existing?.description;
  const ready = !!calendar && (!changed || validDates) && !separateChanges;
  const locked = saving || protectedHistory || (!!existing && !calendar && !error);

  return (
    <form className="space-y-4 rounded-2xl border border-emerald-500/40 bg-slate-900/95 p-4" onSubmit={async (event) => {
      event.preventDefault();
      if (!ready || saving) return;
      await onSave({
        description, amount: Number(amount), purchaseDate, cardId,
        calendarVersion: existing?.calendarVersion,
        calendar: changed ? { ...calendar, dates: [...dates].sort() } : undefined,
      });
    }}>
      {children}
      <div className="grid gap-3 sm:grid-cols-2">
        <label className="text-sm text-slate-400">Descripción
          <input className={field} required value={description} onChange={(event) => setDescription(event.target.value)} />
        </label>
        <label className="text-sm text-slate-400">Monto total
          <input className={field} type="number" min="0.01" step="0.01" required disabled={locked} value={amount} onChange={(event) => setAmount(event.target.value)} />
        </label>
        <label className="text-sm text-slate-400">Fecha de compra
          <input className={field} type="date" required disabled={locked} value={purchaseDate} onChange={(event) => recalculate(event.target.value, cardId)} />
        </label>
        <label className="text-sm text-slate-400">Tarjeta
          <select className={field} disabled={locked} value={cardId ?? ""} onChange={(event) => recalculate(purchaseDate, event.target.value || null)}>
            <option value="">Sin asignar</option>
            {cards.filter((card) => card.active || card.id === cardId).map((card) => <option key={card.id} value={card.id}>{card.name}</option>)}
          </select>
        </label>
      </div>
      {protectedHistory && <p className="text-sm text-amber-200">Historial protegido. Guardá las oportunidades por separado de la descripción.</p>}
      {error ? <p role="alert" className="text-red-300">{error}</p> : calendar ? (
        <div className="space-y-2 text-sm">
          {calendar.cutDate && <p className="text-blue-300">Corte estimado {formatDate(calendar.cutDate)} · Pago estimado {formatDate(calendar.dueDate)}</p>}
          <p className="text-slate-200">Oportunidades: {dates.map(formatDate).join(" · ") || "Sin fecha definida"}</p>
          <p className="text-xs text-slate-400">Son alternativas para pagar el mismo saldo.</p>
          <details>
            <summary className="cursor-pointer text-emerald-300">Editar oportunidades</summary>
            <div className="mt-2 flex flex-wrap gap-2">
              {dates.map((date, index) => (
                <div key={index} className="flex items-center gap-1">
                  <input className={field} type="date" aria-label={`Oportunidad ${index + 1}`} required value={date}
                    onChange={(event) => changeDates(dates.map((value, i) => i === index ? event.target.value : value))} />
                  <Button variant="ghost" aria-label={`Quitar oportunidad ${index + 1}`} disabled={!!cardId && dates.length === 1}
                    onClick={() => changeDates(dates.filter((_, i) => i !== index))}>Quitar</Button>
                </div>
              ))}
            </div>
            <Button variant="ghost" onClick={() => changeDates([...dates, ""])}>Agregar fecha</Button>
            {cardId && !protectedHistory && <BankDateEditor key={calendar.cutDate + "/" + calendar.dueDate} calendar={calendar}
              onApply={(bank) => recalculate(purchaseDate, cardId, bank)} />}
          </details>
          {changed && !validDates && <p role="alert" className="text-amber-200">Usá fechas distintas, posteriores a la compra{cardId && " y hasta el pago al banco"}.</p>}
        </div>
      ) : purchaseDate && <p className="text-sm text-slate-400">Calculando oportunidades…</p>}
      <div className="flex gap-2">
        <Button type="submit" disabled={!ready || saving}>{saving ? "Guardando…" : children ? "Crear caso compartido" : "Guardar compra"}</Button>
        <Button variant="secondary" onClick={onCancel}>Cancelar</Button>
      </div>
    </form>
  );
}

function BankDateEditor({ calendar, onApply }: { calendar: PurchaseCalendar; onApply: (dates: BankDates) => void }) {
  const [cutDate, setCutDate] = useState(calendar.cutDate ?? "");
  const [dueDate, setDueDate] = useState(calendar.dueDate ?? "");
  return (
    <div className="mt-2 flex flex-wrap items-end gap-2 text-slate-400">
      <label>Corte estimado<input className={field} type="date" value={cutDate} onChange={(event) => setCutDate(event.target.value)} /></label>
      <label>Pago estimado<input className={field} type="date" value={dueDate} onChange={(event) => setDueDate(event.target.value)} /></label>
      <Button variant="secondary" disabled={!cutDate || !dueDate || dueDate <= cutDate || (cutDate === calendar.cutDate && dueDate === calendar.dueDate)}
        onClick={() => onApply({ cutDate, dueDate })}>Recalcular</Button>
    </div>
  );
}
