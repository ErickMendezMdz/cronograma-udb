"use client";

import { useRef, useState } from "react";
import type { SupabaseClient } from "@supabase/supabase-js";
import { Button } from "@/components/ui/Button";
import type { NewPaymentInput, RoundingAdjustment, SavingsAccount, SharedCase } from "@/features/recordatorios/types";
import { formatMoney, getInstallmentCoverage, localDateValue } from "@/features/recordatorios/utils";
import { confirmManual, directManualPayment, listCardHistory, listReceipts, payManualCard, previewManual, receiptHistory, reverseManual,
  type CardHistoryRow, type DistributionTarget, type ReceiptHistoryRow, type ReceiptPlan, type ReceiptRequest, type ReceiptSummary } from "@/features/recordatorios/services/remindersService";

const field = "w-full rounded-lg border border-slate-600 bg-slate-950 p-2 text-slate-100";
type Draft = DistributionTarget & { amount: number };
type Props = {
  supabase: SupabaseClient; ownerId: string; cases: SharedCase[]; accounts: SavingsAccount[];
  initial?: NewPaymentInput; initialCaseId?: string; reload: () => Promise<void>; onClose: () => void;
};

export function DistributedPaymentsPanel({ supabase, ownerId, cases, accounts, initial, initialCaseId, reload, onClose }: Props) {
  const initialCase = cases.find((item) => item.id === (initial?.caseId ?? initialCaseId));
  const blank = (caseId = ""): Draft => ({ case_id: caseId, purchase_id: "", participant_id: "", amount: 0 });
  const [payer, setPayer] = useState(initialCase?.participants.find((p) => p.id === initial?.participantId)?.name ?? "");
  const [account, setAccount] = useState(initial?.accountId ?? "");
  const [amount, setAmount] = useState(initial?.amount.toString() ?? "");
  const [date, setDate] = useState(initial?.paidAt ?? localDateValue());
  const [notes, setNotes] = useState(initial?.notes ?? "");
  const [targets, setTargets] = useState<Draft[]>(initial ? [{ ...blank(initial.caseId), participant_id: initial.participantId, amount: initial.amount }] : []);
  const [directMode, setDirectMode] = useState(initial?.route === "direct_card");
  const [rounding, setRounding] = useState(false);
  const [cardHistory, setCardHistory] = useState<CardHistoryRow[] | null>(null);
  const [cardOffset, setCardOffset] = useState(0);
  const [receipt, setReceipt] = useState<ReceiptSummary | null>(null);
  const [plan, setPlan] = useState<ReceiptPlan | null>(null);
  const [previous, setPrevious] = useState<ReceiptPlan | null>(null);
  const [message, setMessage] = useState("");
  const [busy, setBusy] = useState(false);
  const inFlight = useRef(false);
  const [receipts, setReceipts] = useState<ReceiptSummary[] | null>(null);
  const [history, setHistory] = useState<ReceiptHistoryRow[]>([]);
  const [historyReceipt, setHistoryReceipt] = useState<ReceiptSummary | null>(null);
  const [offset, setOffset] = useState(0);
  const [historyOffset, setHistoryOffset] = useState(0);
  const [advance, setAdvance] = useState<Draft>(blank(initialCaseId));
  const [advanceQuota, setAdvanceQuota] = useState(1);
  const [cardAmount, setCardAmount] = useState("");
  const [cardDate, setCardDate] = useState(localDateValue());

  function invalidate() { setPlan(null); setPrevious(null); }
  const request = (): ReceiptRequest => ({
    p_account_id: account, p_payer_name: payer, p_amount: Number(amount), p_received_at: date,
    p_notes: notes, p_targets: targets,
  });
  const labels = (row: { case_id: string; purchase_id: string; participant_id: string }) => {
    const c = cases.find((item) => item.id === row.case_id);
    return [c?.title, c?.purchases.find((p) => p.id === row.purchase_id)?.description, c?.participants.find((p) => p.id === row.participant_id)?.name].filter(Boolean).join(" · ");
  };
  async function run(work: () => Promise<void>) {
    if (inFlight.current) return;
    inFlight.current = true; setBusy(true); setMessage("");
    try { await work(); } catch (error) { setMessage(error instanceof Error ? error.message : "No se pudo confirmar. Reintentá con los mismos datos."); }
    finally { setBusy(false); inFlight.current = false; }
  }
  async function fetchReceipts(page = 0) {
    const result = await listReceipts(supabase, ownerId, page);
    if (result.error) throw new Error(result.error.message);
    setReceipts(result.data ?? []); setOffset(page);
  }
  async function fetchHistory(row: ReceiptSummary, page = 0) {
    const result = await receiptHistory(supabase, ownerId, row.id, page);
    if (result.error) throw new Error(result.error.message);
    setHistoryReceipt(row); setHistory(result.data ?? []); setHistoryOffset(page);
  }
  async function fetchCardHistory(page = 0) {
    const result = await listCardHistory(supabase, ownerId, page);
    if (result.error) throw new Error(result.error.message);
    setCardHistory(result.data ?? []); setCardOffset(page);
  }
  async function refresh() {
    await reload();
    if (receipts) await fetchReceipts(offset);
    if (historyReceipt) await fetchHistory(historyReceipt, historyOffset);
    if (cardHistory) await fetchCardHistory(cardOffset);
  }
  function selectTarget(target: Draft, change: (next: Draft) => void) {
    const c = cases.find((item) => item.id === target.case_id);
    const purchase = c?.purchases.find((item) => item.id === target.purchase_id);
    const purchases = directMode
      ? c?.purchases.filter(item => item.cardId && item.cardId === initial?.cardId &&
          item.shares.some(share => share.participantId === target.participant_id && share.amount > 0))
      : c?.purchases;
    return <>
      <label>Caso<select className={field} disabled={directMode} value={target.case_id} onChange={(e) => change({ ...blank(e.target.value), amount: target.amount })}><option value="">Seleccionar</option>{cases.map((item) => <option key={item.id} value={item.id}>{item.title}</option>)}</select></label>
      <label>Compra<select className={field} value={target.purchase_id} onChange={(e) => change({ ...target, purchase_id: e.target.value })}><option value="">Seleccionar</option>{purchases?.map((item) => <option key={item.id} value={item.id}>{item.description}</option>)}</select></label>
      <label>Responsable<select className={field} disabled={directMode} value={target.participant_id} onChange={(e) => change({ ...target, participant_id: e.target.value })}><option value="">Seleccionar</option>{c?.participants.filter((p) => !purchase || purchase.shares.some((s) => s.participantId === p.id)).map((item) => <option key={item.id} value={item.id}>{item.name}</option>)}</select></label>
      <label>Importe<input className={field} type="number" min="0.01" step="0.01" value={target.amount || ""} onChange={(e) => change({ ...target, amount: Number(e.target.value) })} /></label>
    </>;
  }
  const directTarget = directMode ? targets[0] : undefined;
  const directQuotas = initialCase && directTarget?.purchase_id
    ? getInstallmentCoverage(initialCase).filter(row => row.purchaseId === directTarget.purchase_id)
      .map(row => ({ ...row, pending: row.participantCoverage[directTarget.participant_id]?.pendingCents }))
      .filter(row => row.pending > 0)
    : [];
  const first = directQuotas[0];
  const last = directQuotas.at(-1);
  const actual = Math.round((directTarget?.amount ?? 0) * 100);
  const delta = actual - (first?.pending ?? 0);
  let adjustment: RoundingAdjustment | undefined;
  if (directTarget && first && last && first.number < last.number && Math.abs(delta) === 1) {
    const source = first.participantCoverage[directTarget.participant_id];
    const target = last.participantCoverage[directTarget.participant_id];
    if (!source.receivedCents && !source.cardPaidCents && last.pending > delta && target.pendingToCardCents >= delta) {
      adjustment = {
        case_id: directTarget.case_id, purchase_id: directTarget.purchase_id, participant_id: directTarget.participant_id,
        source_quota: first.number, last_quota: last.number, delta_cents: delta,
        scheduled_cents: source.dueCents, actual_cents: actual, last_before_cents: target.dueCents,
        last_after_cents: target.dueCents - delta, last_paid_cents: target.receivedCents, last_card_cents: target.cardPaidCents,
      };
    }
  }
  const displayPlan = (value: ReceiptPlan) => <div className="space-y-2 text-sm">
    <p>Asignación {formatMoney(value.applied_cents / 100)} · Recuperación {formatMoney(value.recovered_cents / 100)} · Remanente {formatMoney(value.remaining_cents / 100)}</p>
    {value.available_cents !== undefined && <p>Disponible antes del reparto {formatMoney(value.available_cents / 100)}</p>}
    {value.applications.map((row) => <div key={`${row.purchase_id}/${row.participant_id}/${row.installment_number}`} className="rounded-lg bg-slate-950 p-2">{labels(row)} · cuota {row.installment_number} ({row.due_date}) · cubrir {formatMoney(row.amount_cents / 100)} · pendiente {formatMoney(row.pending_after_cents / 100)}</div>)}
    {value.issues.map((issue, index) => <p key={index} className="text-amber-200">{issue.reason === "requested_exceeds_remaining" ? "El importe solicitado supera el remanente." : "Requiere conciliación: revisá aportes, destinos y calendario de " + (issue.target ? labels(issue.target) : "esta recepción")}.</p>)}
  </div>;

  return <section className="space-y-5 rounded-2xl border border-slate-700 bg-slate-900 p-4 text-slate-100">
    <div className="flex items-center justify-between gap-3"><h2 className="text-xl font-semibold">Aportes distribuidos</h2><Button variant="secondary" onClick={onClose}>Cerrar</Button></div>
    {message && <p role="status" className="rounded-lg bg-slate-950 p-3 text-amber-200">{message}</p>}
    {directMode && <div className="space-y-3">
      <h3 className="font-semibold">Pago directo del responsable a su tarjeta</h3>
      <p>Elegí la compra y el responsable. Se aplica desde la primera cuota pendiente y se registra el abono real, sin crear un ingreso bancario.</p>
      <div className="grid gap-2 sm:grid-cols-2">{selectTarget(targets[0] ?? blank(initialCaseId), (next) => {
        setTargets([next]);
        setRounding(false);
      })}</div>
      <p>{date} {notes && "· " + notes}</p>
      {directQuotas.map(row => <p key={row.number}>
        Cuota {row.number} · {row.dueDate} · Pendiente {formatMoney(row.pending / 100)}
      </p>)}
      {first && actual > 0 && delta !== 0 && <label className="flex gap-2">
        <input type="checkbox" checked={rounding} disabled={busy} onChange={event => setRounding(event.target.checked)} />
        La diferencia corresponde al redondeo facturado por el banco
      </label>}
      {rounding && (adjustment ? <p>
        Cuota {adjustment.source_quota} · {formatMoney(adjustment.scheduled_cents / 100)} → {formatMoney(actual / 100)}.
        Cuota {adjustment.last_quota} · {formatMoney(adjustment.last_before_cents / 100)} → {formatMoney(adjustment.last_after_cents / 100)}.
      </p> : <p className="text-amber-200">Requiere revisión. Solo se admite un centavo en una cuota sin pagos previos y con otra cuota pendiente.</p>)}
      <Button disabled={busy || !targets[0]?.purchase_id || !(targets[0].amount > 0) || (rounding && !adjustment)} onClick={() => { if (!window.confirm(rounding ? "¿Confirmar el pago y el ajuste de redondeo mostrado?" : "¿Confirmar pago directo ya realizado por el responsable?")) return; void run(async () => {
        const target = targets[0];
        const result = await directManualPayment(supabase, ownerId, {
          p_case_id: target.case_id, p_purchase_id: target.purchase_id, p_participant_id: target.participant_id,
          p_card_id: initial?.cardId, p_amount: target.amount, p_paid_at: date, p_notes: notes,
          ...(rounding && adjustment ? { p_expected_rounding: adjustment } : {}),
        });
        if (result.error) throw new Error(result.error.message); setDirectMode(false); setTargets([]); setAmount(""); setMessage("Pago directo confirmado."); await refresh();
      }); }}>Confirmar pago directo</Button>
      <Button variant="secondary" disabled={busy} onClick={onClose}>Cancelar pago directo</Button>
    </div>}
    {!directMode && <div className="space-y-3">
      <h3 className="font-semibold">{receipt ? `Distribuir recepción de ${receipt.payer_name}` : "Registrar dinero recibido"}</h3>
      {receipt ? <div className="flex flex-wrap gap-3"><p>Recibido {formatMoney(Number(receipt.amount))}</p><Button variant="secondary" onClick={() => { setReceipt(null); setTargets([]); invalidate(); }}>Nueva recepción</Button></div> : <div className="grid gap-2 sm:grid-cols-2">
        <label>Depositante<input className={field} value={payer} onChange={(e) => { setPayer(e.target.value); invalidate(); }} /></label>
        <label>Cuenta receptora<select className={field} value={account} onChange={(e) => { setAccount(e.target.value); invalidate(); }}><option value="">Seleccionar</option>{accounts.map((item) => <option key={item.id} value={item.id}>{item.name}</option>)}</select></label>
        <label>Monto<input className={field} type="number" step="0.01" min="0.01" value={amount} onChange={(e) => { setAmount(e.target.value); invalidate(); }} /></label>
        <label>Fecha<input className={field} type="date" value={date} onChange={(e) => { setDate(e.target.value); invalidate(); }} /></label>
        <label>Notas<input className={field} value={notes} onChange={(e) => { setNotes(e.target.value); invalidate(); }} /></label>
      </div>}
      {targets.map((target, index) => <div key={index} className="grid gap-2 rounded-lg border border-slate-700 p-3 sm:grid-cols-2 lg:grid-cols-4">{selectTarget(target, (next) => { setTargets(targets.map((item, i) => i === index ? next : item)); invalidate(); })}<Button variant="secondary" onClick={() => { setTargets(targets.filter((_, i) => i !== index)); invalidate(); }}>Quitar destino</Button></div>)}
      <div className="flex flex-wrap gap-2"><Button variant="secondary" disabled={busy} onClick={() => { setTargets([...targets, blank(initialCaseId)]); invalidate(); }}>Agregar destino</Button>
        <Button disabled={busy} onClick={() => run(async () => {
          const result = await previewManual(supabase, ownerId, receipt?.id ?? null, request());
          if (result.error) throw new Error(result.error.message);
          setPlan(result.data); setPrevious(null);
        })}>Revisar {receipt ? "reparto" : "recepción"}</Button></div>
      {plan && <div className="rounded-lg border border-blue-500/40 p-3 space-y-3">
        {previous && <div className="text-slate-400"><h4>Propuesta revisada anteriormente</h4>{displayPlan(previous)}</div>}
        <h4 className="font-semibold">{previous ? "Propuesta actualizada" : "Propuesta"}</h4>{displayPlan(plan)}
        {plan.status === "ready" ? <Button disabled={busy} onClick={() => run(async () => {
          const result = await confirmManual(supabase, ownerId, receipt?.id ?? null, request(), plan);
          if (result.error) throw new Error(result.error.message);
          if (result.data.status !== "confirmed") { setPrevious(plan); setPlan(result.data.preview); setMessage("El servidor actualizó el reparto. Revisá los datos antes de confirmar."); return; }
          invalidate(); setTargets([]); setReceipt(null); setAmount(""); setMessage("Operación confirmada."); await refresh(); await fetchReceipts();
        })}>Confirmar {receipt ? "distribución" : "recepción"}</Button> : <p>La propuesta requiere ajustar los datos antes de confirmar.</p>}
      </div>}
    </div>}
    {!directMode && <div className="space-y-3 border-t border-slate-700 pt-4">
      <h3 className="font-semibold">Adelanto propio a tarjeta</h3>
      <div className="grid gap-2 sm:grid-cols-2 lg:grid-cols-4">{selectTarget(advance, setAdvance)}
        <label>Cuota<input className={field} type="number" min="1" value={advanceQuota} onChange={(e) => setAdvanceQuota(Number(e.target.value))} /></label>
        <label>Fecha<input className={field} type="date" value={cardDate} onChange={(e) => setCardDate(e.target.value)} /></label>
      </div>
      <Button disabled={busy} onClick={() => { if (!window.confirm("¿Confirmar que este abono real a tarjeta ya fue realizado con fondos propios?")) return; void run(async () => {
        const result = await payManualCard(supabase, ownerId, { p_case_id: advance.case_id, p_purchase_id: advance.purchase_id, p_participant_id: advance.participant_id, p_installment_number: advanceQuota, p_application_id: null, p_amount: advance.amount, p_paid_at: cardDate, p_notes: "" });
        if (result.error) throw new Error(result.error.message); setMessage("Adelanto registrado."); setAdvance(blank(initialCaseId)); await refresh();
      }); }}>Registrar adelanto</Button>
    </div>}
    <div className="space-y-3 border-t border-slate-700 pt-4">
      <h3 className="font-semibold">Historial de recepciones</h3>
      <Button variant="secondary" disabled={busy} onClick={() => run(() => fetchReceipts())}>Consultar recepciones</Button>
      {receipts?.map((row) => <article key={row.id} className="rounded-lg bg-slate-950 p-3 space-y-2">
        <p className="font-semibold">{row.payer_name} · {row.received_at}</p>
        <p className="text-sm">Recibido {formatMoney(Number(row.amount))} · Asignado {formatMoney(Number(row.assigned))} · Por repartir {formatMoney(Number(row.amount)-Number(row.assigned))} · Recuperado {formatMoney(Number(row.recovered))} · Abonado a TC {formatMoney(Number(row.card_paid))}</p>
        <div className="flex gap-2"><Button variant="secondary" disabled={busy || Number(row.amount)<=Number(row.assigned)} onClick={() => { setReceipt(row); setTargets([]); invalidate(); window.scrollTo({top:0, behavior:"smooth"}); }}>Distribuir remanente</Button><Button variant="secondary" disabled={busy} onClick={() => run(() => fetchHistory(row))}>Ver asignaciones</Button></div>
      </article>)}
      {receipts && <div className="flex gap-2"><Button variant="secondary" disabled={busy || offset===0} onClick={() => run(() => fetchReceipts(offset-20))}>Anterior</Button><Button variant="secondary" disabled={busy || receipts.length<20} onClick={() => run(() => fetchReceipts(offset+20))}>Siguiente</Button></div>}
      {historyReceipt && <div className="space-y-2"><h4 className="font-medium">Asignaciones de {historyReceipt.payer_name}</h4>
        {history.map((row) => <article key={row.id} className="rounded-lg border border-slate-700 p-3 space-y-2">
          <p>{labels(row)} · cuota {row.installment_number} · {formatMoney(Number(row.amount))}</p>
          <p className="text-sm">{row.reversed_at ? `Revertida ${row.reversed_at.slice(0,10)} · ${row.reversal_reason ?? ""}` : `Vigente · Recuperado ${formatMoney(Number(row.recovered))} · A TC ${formatMoney(Number(row.card_paid))} · Disponible ${formatMoney(Number(row.amount)-Number(row.card_paid)-Number(row.recovered))}`}</p>
          {!row.reversed_at && <div className="flex flex-wrap gap-2">
            {Number(row.amount)>Number(row.card_paid)+Number(row.recovered) && <><input aria-label="Monto del abono real" className="rounded border border-slate-600 bg-slate-950 p-2 w-28" type="number" step="0.01" value={cardAmount} onChange={(e) => setCardAmount(e.target.value)} /><Button disabled={busy} onClick={() => { if (!window.confirm("¿Confirmar abono real a tarjeta desde esta asignación?")) return; void run(async () => {
              const result = await payManualCard(supabase, ownerId, { p_case_id: row.case_id, p_purchase_id: row.purchase_id, p_participant_id: row.participant_id, p_installment_number: row.installment_number, p_application_id: row.id, p_amount: Number(cardAmount), p_paid_at: cardDate, p_notes: "" });
              if (result.error) throw new Error(result.error.message); setCardAmount(""); setMessage("Abono registrado."); await refresh();
            }); }}>Registrar abono a TC</Button></>}
            <Button variant="danger" disabled={busy || Number(row.card_paid)>0} onClick={() => { const reason = window.prompt("Motivo de la reversión"); if (!reason?.trim() || !window.confirm("¿Confirmar reversión de esta asignación?")) return; void run(async () => {
              const result = await reverseManual(supabase, ownerId, row.id, reason);
              if (result.error) throw new Error(result.error.message); setMessage("Asignación revertida."); await refresh();
            }); }}>Revertir</Button>
          </div>}
        </article>)}
        <div className="flex gap-2"><Button variant="secondary" disabled={busy || historyOffset===0} onClick={() => run(() => fetchHistory(historyReceipt,historyOffset-20))}>Anterior</Button><Button variant="secondary" disabled={busy || history.length<20} onClick={() => run(() => fetchHistory(historyReceipt,historyOffset+20))}>Siguiente</Button></div>
      </div>}
    </div>
    <div className="space-y-2 border-t border-slate-700 pt-4"><h3 className="font-semibold">Historial de abonos reales y adelantos</h3>
      <Button variant="secondary" disabled={busy} onClick={() => run(() => fetchCardHistory())}>Consultar abonos a TC</Button>
      {cardHistory?.map((row) => <p key={row.id} className="rounded-lg bg-slate-950 p-2">{labels(row)} · cuota {row.installment_number} · {row.allocated_at} · {row.source_type === "owner_advance" ? "Adelanto propio" : "Pago a tarjeta"} · {formatMoney(Number(row.amount))}</p>)}
      {cardHistory && <div className="flex gap-2"><Button variant="secondary" disabled={busy || cardOffset === 0} onClick={() => run(() => fetchCardHistory(cardOffset-20))}>Anterior</Button><Button variant="secondary" disabled={busy || cardHistory.length<20} onClick={() => run(() => fetchCardHistory(cardOffset+20))}>Siguiente</Button></div>}
    </div>
    <div className="space-y-2 border-t border-slate-700 pt-4"><h3 className="font-semibold">Conciliación histórica</h3>{cases.filter((item) => item.financialIssues?.length).map((item) => <details key={item.id}><summary>{item.title} · {item.financialIssues?.length} fuentes pendientes</summary>{item.financialIssues?.map((issue) => <p key={issue.source_id} className="text-sm text-amber-200">{item.participants.find((person) => person.id===issue.participant_id)?.name} · {issue.reason} ({issue.source_id})</p>)}</details>)}</div>
  </section>;
}
