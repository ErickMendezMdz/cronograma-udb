"use client";

import { useRef, useState } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import type { SupabaseClient } from "@supabase/supabase-js";
import { Button } from "@/components/ui/Button";
import type { SavingsAccount, SharedCase } from "../types";
import { formatMoney, getInstallmentCoverage, localDateValue } from "../utils";
import type { DistributionTarget, ReceiptRequest } from "../services/remindersService";
import { approveDotProposal, linkDotProposal, listDotProposals, loadDotObligations, rejectDotProposal, reviewDotProposal, submitDotProposal, type DotProposal, type DotReview } from "../services/dotService";

const field = "w-full rounded-lg border border-slate-600 bg-slate-950 p-2 text-slate-100";
const panel = "space-y-4 rounded-2xl border border-slate-700 bg-slate-900 p-4";
const blankTarget = (): DistributionTarget => ({ case_id: "", purchase_id: "", participant_id: "", amount: 0 });
const blankRequest = (): ReceiptRequest => ({ p_account_id: "", p_payer_name: "", p_amount: 0, p_received_at: localDateValue(), p_notes: "", p_targets: [] });
const statuses = { pending: "Pendiente", approved: "Aprobada", rejected: "Rechazada", linked: "Vinculada" };
const labelTarget = (cases: SharedCase[], row: Omit<DistributionTarget, "amount">) => {
  const c = cases.find(item => item.id === row.case_id);
  return [c?.title ?? row.case_id, c?.purchases.find(p => p.id === row.purchase_id)?.description ?? row.purchase_id, c?.participants.find(p => p.id === row.participant_id)?.name ?? row.participant_id].join(" · ");
};

function useAction() {
  const [message, setMessage] = useState("");
  const [busy, setBusy] = useState(false);
  const running = useRef(false);
  async function run(action: () => Promise<void>) {
    if (running.current) return;
    running.current = true; setBusy(true); setMessage("");
    try { await action(); }
    catch (error) { setMessage(error instanceof Error ? error.message : "Error de conexión. Reintentá con los mismos datos."); }
    finally { running.current = false; setBusy(false); }
  }
  return { message, setMessage, busy, run };
}

function ProposalFields({ request, onChange, cases, accounts, lockedAccount, disabled }: {
  request: ReceiptRequest; onChange: (request: ReceiptRequest) => void; cases: SharedCase[];
  accounts: SavingsAccount[]; lockedAccount?: boolean; disabled: boolean;
}) {
  const update = (fields: Partial<ReceiptRequest>) => onChange({ ...request, ...fields });
  const editTarget = (index: number, target: DistributionTarget) => update({ p_targets: request.p_targets.map((row, i) => i === index ? target : row) });
  return <fieldset disabled={disabled} className="space-y-3">
    <div className="grid gap-3 sm:grid-cols-2">
      <label>Depositante<input className={field} required value={request.p_payer_name} onChange={e => update({ p_payer_name: e.target.value })} /></label>
      <label>Cuenta receptora<select className={field} disabled={lockedAccount} required value={request.p_account_id} onChange={e => update({ p_account_id: e.target.value })}>
        <option value="">Seleccionar</option>{accounts.filter(a => a.active || a.id === request.p_account_id).map(a => <option key={a.id} value={a.id}>{a.name}</option>)}
        {request.p_account_id && !accounts.some(a => a.id === request.p_account_id) && <option value={request.p_account_id}>Cuenta ya no disponible</option>}
      </select></label>
      <label>Monto<input className={field} type="number" min="0.01" step="0.01" required value={request.p_amount || ""} onChange={e => update({ p_amount: Number(e.target.value) })} /></label>
      <label>Fecha<input className={field} type="date" required value={request.p_received_at} onChange={e => update({ p_received_at: e.target.value })} /></label>
      <label className="sm:col-span-2">Notas<input className={field} value={request.p_notes} onChange={e => update({ p_notes: e.target.value })} /></label>
    </div>
    {request.p_targets.map((target, index) => {
      const c = cases.find(item => item.id === target.case_id);
      const p = c?.purchases.find(item => item.id === target.purchase_id);
      return <div key={index} className="grid gap-2 rounded-xl border border-slate-700 p-3 sm:grid-cols-2 lg:grid-cols-4">
        <label>Caso<select className={field} value={target.case_id} required onChange={e => editTarget(index, { ...blankTarget(), case_id: e.target.value, amount: target.amount })}><option value="">Seleccionar</option>{cases.filter(item => item.status === "active" || item.id === target.case_id).map(item => <option key={item.id} value={item.id}>{item.title}</option>)}</select></label>
        <label>Compra<select className={field} value={target.purchase_id} required onChange={e => editTarget(index, { ...target, purchase_id: e.target.value, participant_id: "" })}><option value="">Seleccionar</option>{c?.purchases.map(item => <option key={item.id} value={item.id}>{item.description}</option>)}</select></label>
        <label>Responsable<select className={field} value={target.participant_id} required onChange={e => editTarget(index, { ...target, participant_id: e.target.value })}><option value="">Seleccionar</option>{c?.participants.filter(item => p?.shares.some(s => s.participantId === item.id)).map(item => <option key={item.id} value={item.id}>{item.name}</option>)}</select></label>
        <label>Importe<input className={field} type="number" min="0.01" step="0.01" required value={target.amount || ""} onChange={e => editTarget(index, { ...target, amount: Number(e.target.value) })} /></label>
        <Button type="button" variant="secondary" onClick={() => update({ p_targets: request.p_targets.filter((_, i) => i !== index) })}>Quitar destino</Button>
      </div>;
    })}
    <Button type="button" variant="secondary" disabled={request.p_targets.length >= 50} onClick={() => update({ p_targets: [...request.p_targets, blankTarget()] })}>Agregar destino</Button>
  </fieldset>;
}

export function DotDashboard({ client }: { client: SupabaseClient }) {
  const router = useRouter();
  const [data, setData] = useState<Awaited<ReturnType<typeof loadDotObligations>> | null>(null);
  const [request, setRequest] = useState(blankRequest);
  const [reference, setReference] = useState("");
  const [email, setEmail] = useState("");
  const [filter, setFilter] = useState("");
  const action = useAction();
  return <div className="space-y-4">
    <div className="flex justify-between gap-3"><h1 className="text-2xl font-semibold">Acceso de Dot</h1><Link className="underline" href="/pretty-escritorio">Pretty Salon</Link><Button variant="secondary" onClick={() => action.run(async () => { await client.auth.signOut(); router.replace("/login"); })}>Salir</Button></div>
    <section className={panel}>
      <h2 className="text-lg font-semibold">Obligaciones pendientes</h2>
      <Button disabled={action.busy} onClick={() => action.run(async () => setData(await loadDotObligations(client)))}>Consultar obligaciones</Button>
      {data && <>
        <label>Filtrar por persona, caso o compra<input className={field} value={filter} onChange={e => setFilter(e.target.value)} /></label>
        {data.cases.flatMap(c => getInstallmentCoverage(c).flatMap(row => c.participants.map(person => {
          const coverage = row.participantCoverage[person.id];
          const names = [c.title, row.purchaseDescription, person.name].join(" · ");
          if (!coverage?.pendingCents || !names.toLowerCase().includes(filter.toLowerCase())) return null;
          const target = { case_id: c.id, purchase_id: row.purchaseId, participant_id: person.id, amount: coverage.pendingCents / 100 };
          const issue = c.financialIssues?.some(item => item.participant_id === person.id);
          return <div key={row.purchaseId + "/" + row.number + "/" + person.id} className="rounded-lg bg-slate-950 p-3">
            <p>{names} · cuota {row.number} · {row.dueDate}</p><p>Pendiente {formatMoney(target.amount)} {issue && "· Requiere conciliación"}</p>
            <Button variant="secondary" type="button" disabled={action.busy || !!issue} onClick={() => setRequest(current => ({ ...current, p_targets: [...current.p_targets.filter(item => !(item.purchase_id === target.purchase_id && item.participant_id === target.participant_id)), target] }))}>Agregar al borrador</Button>
          </div>;
        })))}
      </>}
    </section>
    {data && <form className={panel} onSubmit={e => { e.preventDefault(); void action.run(async () => {
      const result = await submitDotProposal(client, reference, email, request);
      action.setMessage("Propuesta " + result.proposal_id + " · " + result.status);
    }); }}>
      <h2 className="text-lg font-semibold">Preparar propuesta</h2>
      <label>Referencia bancaria única<input required maxLength={160} className={field} value={reference} onChange={e => setReference(e.target.value)} /></label>
      <label>ID del mensaje de Gmail (opcional)<input maxLength={300} className={field} value={email} onChange={e => setEmail(e.target.value)} /></label>
      <ProposalFields request={request} onChange={setRequest} cases={data.cases} accounts={data.accounts} disabled={action.busy} />
      <Button type="submit" disabled={action.busy}>Enviar propuesta a Erick</Button>
    </form>}
    {action.message && <p role="status" className="break-words rounded-lg border border-slate-600 p-3">{action.message}</p>}
  </div>;
}

export function OwnerProposals({ client, cases, accounts, reload, onClose }: {
  client: SupabaseClient; cases: SharedCase[]; accounts: SavingsAccount[]; reload: () => Promise<void>; onClose: () => void;
}) {
  const action = useAction();
  const [rows, setRows] = useState<DotProposal[] | null>(null);
  const [offset, setOffset] = useState(0);
  const [selected, setSelected] = useState<DotProposal | null>(null);
  const [request, setRequest] = useState(blankRequest);
  const [review, setReview] = useState<DotReview | null>(null);
  const [distinct, setDistinct] = useState(false);
  const [reason, setReason] = useState("");
  async function fetchPage(page: number) { setRows(await listDotProposals(client, page)); setOffset(page); }
  function select(proposal: DotProposal) { setSelected(proposal); setRequest(proposal.request); setReview(null); setDistinct(false); setReason(""); }
  async function finish(message: string) {
    setSelected(null); setReview(null); action.setMessage(message);
    try { await reload(); await fetchPage(offset); } catch { action.setMessage(message + ". Recargá el portal para actualizar la lista."); }
  }
  return <div className="space-y-4">
    <Button variant="secondary" onClick={onClose} disabled={action.busy}>Volver</Button>
    <section className={panel}>
      <h1 className="text-xl font-semibold">Propuestas de Dot</h1>
      <Button disabled={action.busy} onClick={() => action.run(() => fetchPage(0))}>Consultar propuestas</Button>
      {rows?.map(row => <div key={row.id} className="rounded-lg bg-slate-950 p-3 space-y-1">
        <p>{row.request.p_payer_name} · {formatMoney(row.request.p_amount)} · {row.request.p_received_at} · {statuses[row.status]}</p>
        <p className="break-all text-sm text-slate-400">Referencia {row.reference}</p>
        {row.resolution_note && <p>{row.resolution_note}</p>}
        {row.status === "pending" && <Button variant="secondary" disabled={action.busy} onClick={() => select(row)}>Revisar</Button>}
      </div>)}
      {rows?.length === 0 && <p>No hay propuestas en esta página.</p>}
      <div className="flex gap-2"><Button variant="secondary" disabled={!offset || action.busy} onClick={() => action.run(() => fetchPage(offset - 20))}>Anterior</Button><Button variant="secondary" disabled={rows?.length !== 20 || action.busy} onClick={() => action.run(() => fetchPage(offset + 20))}>Siguiente</Button></div>
    </section>
    {selected && <section className={panel}>
      <h2 className="text-lg font-semibold">Revisar depósito {selected.reference}</h2>
      <p className="text-sm text-slate-400">La cuenta y referencia identifican el depósito. Podés modificar los demás datos.</p>
      <form className="space-y-3" onSubmit={e => { e.preventDefault(); void action.run(async () => {
        const next = await reviewDotProposal(client, selected, request);
        setSelected(next.proposal); setRequest(next.proposal.request); setReview(next); setDistinct(false);
      }); }}>
        <ProposalFields request={request} onChange={next => { setRequest(next); setReview(null); setDistinct(false); }} cases={cases} accounts={accounts} lockedAccount disabled={action.busy} />
        <Button type="submit" disabled={action.busy}>Guardar cambios y calcular reparto</Button>
      </form>
      {review && <div className="space-y-3 rounded-xl border border-blue-800 p-3">
        <h3 className="font-semibold">Propuesta calculada por el servidor</h3>
        <p>Asignación {formatMoney(review.preview.applied_cents / 100)} · Recuperación {formatMoney(review.preview.recovered_cents / 100)} · Remanente {formatMoney(review.preview.remaining_cents / 100)}</p>
        {review.preview.applications.map(row => <p key={row.purchase_id + row.participant_id + row.installment_number} className="rounded bg-slate-950 p-2">{labelTarget(cases, row)} · cuota {row.installment_number} · {row.due_date} · cubrir {formatMoney(row.amount_cents / 100)} · pendiente {formatMoney(row.pending_after_cents / 100)}</p>)}
        {review.preview.issues.map((issue, index) => <p key={index} className="text-amber-200">Requiere revisión: {issue.reason} {issue.target && labelTarget(cases, issue.target)}</p>)}
        {review.duplicates.length > 0 && <div className="space-y-2 rounded-lg border border-amber-700 p-3">
          <p>Existen ingresos por la misma cuenta, fecha e importe. Revisá si corresponden a este depósito.</p>
          {review.duplicates.map(candidate => <div key={candidate.id} className="space-y-1"><p>{candidate.payer} · {candidate.date} · {formatMoney(candidate.amount)} {candidate.linked ? "· Ya vinculado" : ""}</p>
            <Button variant="secondary" disabled={action.busy || candidate.linked} onClick={() => action.run(async () => {
              if (!window.confirm("¿Vincular este depósito al ingreso existente?")) return;
              await linkDotProposal(client, review.proposal, candidate); await finish("Depósito vinculado");
            })}>Vincular ingreso existente</Button></div>)}
          <label className="flex gap-2"><input type="checkbox" checked={distinct} onChange={e => setDistinct(e.target.checked)} /> Confirmo que se trata de otro depósito.</label>
        </div>}
        <Button disabled={action.busy || review.preview.status !== "ready" || (review.duplicates.length > 0 && !distinct)} onClick={() => action.run(async () => {
          const result = await approveDotProposal(client, review, distinct);
          if (result.status === "confirmed") { await finish("Recepción confirmada " + result.receipt_id); return; }
          setDistinct(false);
          setReview({ ...review, preview: result.preview ?? review.preview, duplicates: result.duplicates ?? review.duplicates });
          action.setMessage("Los datos vigentes cambiaron o requieren conciliación. Revisá la propuesta actualizada antes de confirmar.");
        })}>Aprobar y registrar recepción</Button>
      </div>}
      <label>Motivo de rechazo<input className={field} value={reason} onChange={e => setReason(e.target.value)} /></label>
      <Button variant="secondary" disabled={!reason.trim() || action.busy} onClick={() => action.run(async () => {
        if (!window.confirm("¿Rechazar la propuesta?")) return;
        await rejectDotProposal(client, selected, reason); await finish("Propuesta rechazada");
      })}>Rechazar propuesta</Button>
    </section>}
    {action.message && <p role="status" className="break-words rounded-lg border border-slate-600 p-3">{action.message}</p>}
  </div>;
}
