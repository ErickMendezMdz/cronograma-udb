"use client";

import { useRef, useState } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import type { SupabaseClient } from "@supabase/supabase-js";
import { DotPurchaseSummary } from "./DotPurchaseSummary";
import { Button } from "@/components/ui/Button";
import type { SavingsAccount, SharedCase } from "../types";
import { formatMoney, getInstallmentCoverage, localDateValue } from "../utils";
import type { DistributionTarget } from "../services/remindersService";
import {
  approveDotProposal, decidePurchaseProposal, getPurchaseProposal, linkDotProposal, listDotProposals,
  decideDirectProposal, listDirectProposals, loadDotDirectCards, reopenDirectProposal, reviewDirectRounding, type DirectCard, type DirectProposal,
  listPurchaseProposals, loadDotObligations, loadDotSpotify, loadPurchaseCatalog, rejectDotProposal,
  reviewDotProposal, submitCompactProposal, submitDotProposal, type DotProposal, type DotReview,
  type DotReceiptRequest, type PurchaseCatalog, type PurchaseProposal, type SpotifyPending, type SpotifyTarget,
} from "../services/dotService";

const field = "w-full rounded-lg border border-slate-600 bg-slate-950 p-2 text-slate-100";
const panel = "space-y-4 rounded-2xl border border-slate-700 bg-slate-900 p-4";
const blankTarget = (): DistributionTarget => ({ case_id: "", purchase_id: "", participant_id: "", amount: 0 });
const blankRequest = (): DotReceiptRequest => ({ p_account_id: "", p_payer_name: "", p_amount: 0, p_received_at: localDateValue(), p_notes: "", p_targets: [], p_spotify_targets: [] });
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

function ProposalFields({ request, onChange, cases, accounts, spotify, lockedAccount, disabled }: {
  request: DotReceiptRequest; onChange: (request: DotReceiptRequest) => void; cases: SharedCase[];
  accounts: SavingsAccount[]; spotify: SpotifyPending[]; lockedAccount?: boolean; disabled: boolean;
}) {
  const update = (fields: Partial<DotReceiptRequest>) => onChange({ ...request, ...fields });
  const editTarget = (index: number, target: DistributionTarget) => update({ p_targets: request.p_targets.map((row, i) => i === index ? target : row) });
  const spotifyTargets = request.p_spotify_targets ?? [];
  const editSpotify = (index: number, target: SpotifyTarget) => update({ p_spotify_targets: spotifyTargets.map((row, i) => i === index ? target : row) });
  const spotifyMembers = [...new Map(spotify.map(item => [item.member_id, item.name])).entries()];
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
    <Button type="button" variant="secondary" disabled={request.p_targets.length >= 50} onClick={() => update({ p_targets: [...request.p_targets, blankTarget()] })}>Agregar destino Recordatorios</Button>
    {spotifyTargets.map((target, index) => {
      const pending = spotify.filter(item => item.member_id === target.member_id).sort((a,b) => a.billing_month.localeCompare(b.billing_month));
      return <div key={index} className="grid gap-2 rounded-xl border border-emerald-800 p-3 sm:grid-cols-3">
        <label>Miembro Spotify<select className={field} required value={target.member_id} onChange={e => {
          const first = spotify.filter(item => item.member_id === e.target.value).sort((a,b) => a.billing_month.localeCompare(b.billing_month))[0];
          editSpotify(index, { member_id: e.target.value, billing_month: first?.billing_month ?? "", amount: first ? first.pending_cents / 100 : 0 });
        }}><option value="">Seleccionar</option>{spotifyMembers.map(([id,name]) => <option key={id} value={id}>{name}</option>)}
        {target.member_id && !spotifyMembers.some(([id]) => id === target.member_id) && <option value={target.member_id}>{target.member_id} (sin pendientes vigentes)</option>}</select></label>
        <label>Primera mensualidad<input className={field} type="month" required value={target.billing_month} onChange={e => editSpotify(index,{...target,billing_month:e.target.value})} /></label>
        <label>Importe Spotify<input className={field} required type="number" step="0.01" min="0.01" value={target.amount || ""} onChange={e => editSpotify(index,{...target,amount:Number(e.target.value)})} /></label>
        {pending[0] && <p className="text-sm text-slate-400">Primera vigente {pending[0].billing_month} · {formatMoney(pending[0].pending_cents/100)}</p>}
        <Button variant="secondary" type="button" onClick={() => update({p_spotify_targets:spotifyTargets.filter((_,i)=>i!==index)})}>Quitar Spotify</Button>
      </div>;
    })}
    <Button type="button" variant="secondary" disabled={spotifyTargets.length >= 50} onClick={() => update({p_spotify_targets:[...spotifyTargets,{member_id:"",billing_month:"",amount:0}]})}>Agregar destino Spotify</Button>
  </fieldset>;
}

export function DotDashboard({ client }: { client: SupabaseClient }) {
  const router = useRouter();
  const [data, setData] = useState<Awaited<ReturnType<typeof loadDotObligations>> | null>(null);
  const [spotify, setSpotify] = useState<SpotifyPending[]>([]);
  const [compact, setCompact] = useState("");
  const [directCards, setDirectCards] = useState<DirectCard[]>([]);
  const [directResult, setDirectResult] = useState<DirectProposal["preview"]["applications"]>([]);
  const compactField = useRef<HTMLTextAreaElement>(null);
  const [catalog, setCatalog] = useState<PurchaseCatalog | null>(null);
  const [purchase, setPurchase] = useState<PurchaseProposal | null>(null);
  const [proposalId, setProposalId] = useState("");
  const [request, setRequest] = useState(blankRequest);
  const [reference, setReference] = useState("");
  const [email, setEmail] = useState("");
  const [filter, setFilter] = useState("");
  const action = useAction();
  function addDirectTarget(card: DirectCard, target: DistributionTarget) {
    const draft = compact ? JSON.parse(compact) : null;
    if (draft?.kind !== "direct_card" || draft.card_id !== card.card_id || !Array.isArray(draft.targets)) {
      throw new Error("Primero prepará un pago directo para esta tarjeta.");
    }
    if (draft.targets.some((item: DistributionTarget) => item.purchase_id === target.purchase_id)) {
      throw new Error("Esta compra ya está en el pago. Ajustá el importe en la entrada compacta.");
    }
    const targets = [...draft.targets, target];
    const amount = targets.reduce((sum, item) => sum + Math.round(item.amount * 100), 0) / 100;
    setDirectResult([]);
    setCompact(JSON.stringify({ ...draft, amount, targets }, null, 2));
    compactField.current?.focus();
  }
  return <div className="space-y-4">
    <div className="flex justify-between gap-3"><h1 className="text-2xl font-semibold">Acceso de Dot</h1><Link className="underline" href="/pretty-escritorio">Pretty Salon</Link><Button variant="secondary" onClick={() => action.run(async () => { await client.auth.signOut(); router.replace("/login"); })}>Salir</Button></div>
    <section className={panel}>
      <h2 className="text-lg font-semibold">Obligaciones pendientes</h2>
      <Button disabled={action.busy} onClick={() => action.run(async () => {
        const [next, monthly] = await Promise.all([loadDotObligations(client), loadDotSpotify(client)]);
        setData(next);
        setSpotify(monthly);
        setDirectCards(await loadDotDirectCards(client));
        setCatalog(await loadPurchaseCatalog(client));
      })}>Consultar obligaciones</Button>
      {data && <>
        <label>Filtrar por persona, caso o compra<input className={field} value={filter} onChange={e => setFilter(e.target.value)} /></label>
        {data.cases.flatMap(c => getInstallmentCoverage(c).flatMap(row => c.participants.map(person => {
          const coverage = row.participantCoverage[person.id];
          const card = directCards.find(item => item.purchase_id === row.purchaseId);
          const names = [c.title, row.purchaseDescription, person.name, card?.name].filter(Boolean).join(" · ");
          if (!coverage?.pendingCents || !names.toLowerCase().includes(filter.toLowerCase())) return null;
          const target = { case_id: c.id, purchase_id: row.purchaseId, participant_id: person.id, amount: coverage.pendingCents / 100 };
          const issue = c.financialIssues?.some(item => item.participant_id === person.id);
          return <div key={row.purchaseId + "/" + row.number + "/" + person.id} className="rounded-lg bg-slate-950 p-3">
            <p>{names} · cuota {row.number} · {row.dueDate}</p><p>Pendiente {formatMoney(target.amount)} {issue && "· Requiere conciliación"}</p>
            <Button variant="secondary" type="button" disabled={action.busy || !!issue} onClick={() => setRequest(current => ({ ...current, p_targets: [...current.p_targets.filter(item => !(item.purchase_id === target.purchase_id && item.participant_id === target.participant_id)), target] }))}>Agregar al borrador</Button>
            {card && <Button variant="secondary" type="button" disabled={action.busy || !!issue} onClick={() => {
              setDirectResult([]);
              setCompact(JSON.stringify({ kind: "direct_card", reference: "", amount: target.amount, targets: [target],
                card_id: card.card_id, paid_at: localDateValue() }, null, 2));
              compactField.current?.focus();
            }}>Preparar pago directo a TC</Button>}
            {card && <Button variant="secondary" type="button" disabled={action.busy || !!issue || !compact}
              onClick={() => action.run(async () => addDirectTarget(card, target))}>Agregar compra al pago</Button>}
          </div>;
        })))}
        <h3 className="font-semibold">Spotify Familiar</h3>
        {!spotify.length && <p className="text-sm text-slate-400">No hay mensualidades pendientes.</p>}
        {spotify.filter(item => item.name.toLowerCase().includes(filter.toLowerCase())).map(item => <div key={item.member_id+item.billing_month} className="rounded-lg bg-slate-950 p-3">
          <p>{item.name} · {item.billing_month} · Cuota {formatMoney(item.due_cents/100)} · Pendiente {formatMoney(item.pending_cents/100)}</p>
          <Button type="button" variant="secondary" disabled={action.busy || spotify.some(row => row.member_id===item.member_id && row.billing_month<item.billing_month)} onClick={() => setRequest(current => ({...current,p_spotify_targets:[...(current.p_spotify_targets ?? []).filter(row=>row.member_id!==item.member_id),{member_id:item.member_id,billing_month:item.billing_month,amount:item.pending_cents/100}]}))}>Agregar primera mensualidad</Button>
        </div>)}
        <details><summary>Identificadores para entrada compacta</summary><pre className="whitespace-pre-wrap break-all text-xs">{JSON.stringify({accounts:data.accounts.map(a=>({id:a.id,name:a.name})),recordatorios:data.cases.flatMap(c=>getInstallmentCoverage(c).flatMap(row=>c.participants.filter(p=>row.participantCoverage[p.id]?.pendingCents).map(p=>({case_id:c.id,purchase_id:row.purchaseId,participant_id:p.id,case:c.title,description:row.purchaseDescription,name:p.name,installment:row.number,due_date:row.dueDate,pending_cents:row.participantCoverage[p.id].pendingCents})))),tarjetas:directCards,spotify},null,2)}</pre></details>
      </>}
    </section>
    {data && <form className={panel} onSubmit={e => { e.preventDefault(); void action.run(async () => {
      const entry = await submitCompactProposal(client, compact);
      setDirectResult(entry.kind === "direct_card" ? entry.result.applications : []);
      if (entry.kind === "purchase") {
        setPurchase(entry.result);
        setProposalId(entry.result.id);
      } else {
        setPurchase(null);
        action.setMessage("Propuesta " + entry.result.proposal_id + " · " + statuses[entry.result.status]);
      }
    }); }}>
      <h2 className="text-lg font-semibold">Entrada compacta</h2>
      <details>
        <summary>Pago directo a TC</summary>
        <p>Completá la referencia, la fecha y el monto total. Distribuí el total entre compras de la misma tarjeta. Cada importe cubre las cuotas más antiguas de su compra.</p>
        <pre className="whitespace-pre-wrap break-all text-xs">{'{"kind":"direct_card","reference":"...","card_id":"...","paid_at":"AAAA-MM-DD","amount":133.34,"targets":[{"case_id":"...","purchase_id":"...","participant_id":"...","amount":120.21},{"case_id":"...","purchase_id":"...","participant_id":"...","amount":13.13}]}'}</pre>
      </details>
      {catalog && <details>
        <summary className="cursor-pointer">Tarjetas y casos para compras solicitadas por Erick</summary>
        <pre className="whitespace-pre-wrap break-all text-xs">{JSON.stringify(catalog, null, 2)}</pre>
        <p className="text-sm text-slate-400">Prepará una compra solo a pedido de Erick. Consultale si faltan datos o hay coincidencias. Para corregir, conservá requestId e indicá la revisión vigente.</p>
        <pre className="whitespace-pre-wrap break-all text-xs">{'{"kind":"purchase","requestId":"UUID","purchase":{"caseType":"shared","title":"Caso","participantNames":["Ana"],"description":"Compra","amount":25,"purchaseDate":"AAAA-MM-DD","cardId":null}}'}</pre>
      </details>}
      <label>Propuesta (JSON)<textarea ref={compactField} className={field+" min-h-40 font-mono text-xs"} value={compact} onChange={e => { setCompact(e.target.value); setDirectResult([]); }} required placeholder={'{"reference":"...","email_message_id":"","p_account_id":"...","p_payer_name":"...","p_amount":25,"p_received_at":"AAAA-MM-DD","p_notes":"","p_targets":[{"case_id":"...","purchase_id":"...","participant_id":"...","amount":20}],"p_spotify_targets":[{"member_id":"...","billing_month":"AAAA-MM","amount":5}]}'} /></label>
      <Button type="submit" disabled={action.busy}>Preparar propuesta para Erick</Button>
      {directResult.map(row => <p key={row.purchase_id + "/" + row.installment_number}>
        {labelTarget(data.cases, row)} · Cuota {row.installment_number} · {row.due_date} · {formatMoney(row.amount_cents / 100)} · Pendiente {formatMoney(row.pending_after_cents / 100)}
      </p>)}
    </form>}
    {catalog && <section className={panel}>
      {purchase && <DotPurchaseSummary proposal={purchase} />}
      <div className="flex flex-wrap items-end gap-2">
        <label className="flex-1">ID de propuesta de compra
          <input className={field} value={proposalId} onChange={event => setProposalId(event.target.value)} />
        </label>
        <Button variant="secondary" disabled={!proposalId.trim() || action.busy} onClick={() => action.run(async () => {
          const result = await getPurchaseProposal(client, proposalId.trim());
          setPurchase(result);
          if (!result) action.setMessage("Propuesta no disponible.");
        })}>Verificar estado</Button>
      </div>
    </section>}
    {data && <form className={panel} onSubmit={e => { e.preventDefault(); void action.run(async () => {
      const result = await submitDotProposal(client, reference, email, request);
      action.setMessage("Propuesta " + result.proposal_id + " · " + result.status);
    }); }}>
      <h2 className="text-lg font-semibold">Preparar propuesta</h2>
      <label>Referencia bancaria única<input required maxLength={160} className={field} value={reference} onChange={e => setReference(e.target.value)} /></label>
      <label>ID del mensaje de Gmail (opcional)<input maxLength={300} className={field} value={email} onChange={e => setEmail(e.target.value)} /></label>
      <ProposalFields request={request} onChange={setRequest} cases={data.cases} accounts={data.accounts} spotify={spotify} disabled={action.busy} />
      <Button type="submit" disabled={action.busy}>Enviar propuesta a Erick</Button>
    </form>}
    {action.message && <p role="status" className="break-words rounded-lg border border-slate-600 p-3">{action.message}</p>}
  </div>;
}

export function DirectPaymentSummary({ proposal, busy, onDecision, onRounding, onReopen }: {
  proposal: DirectProposal;
  busy: boolean;
  onDecision: (decision: "approved" | "rejected", distinct: boolean) => void;
  onRounding: (purchaseId: string, source: number | null) => void;
  onReopen: () => void;
}) {
  const [distinct, setDistinct] = useState(false);
  const { preview, status } = proposal;
  const pending = status === "pending" || status === "review_required";
  const duplicate = preview.duplicates.some(item => item.same_reference);
  return <article className="space-y-2 rounded-xl bg-slate-950 p-3">
    <p className="font-semibold">{preview.card} · {formatMoney(proposal.amount)} · {proposal.paid_at}</p>
    <p className="break-all text-sm">Referencia {proposal.reference} · Revisión {proposal.revision} · {status === "review_required" ? "Revisá los cambios" : statuses[status]}</p>
    {proposal.reopen_history?.map(item => <p key={item.revision} className="text-sm text-slate-400">
      Revisión {item.revision} · Rechazada el {new Date(item.decided_at).toLocaleString("es-SV")} · Reabierta el {new Date(item.reopened_at).toLocaleString("es-SV")}
    </p>)}
    {preview.purchases?.map(item => <p key={item.purchase_id}>
      {item.participant} · {item.title} · {item.description} · {formatMoney(item.amount_cents / 100)}
    </p>)}
    {!preview.purchases && preview.description && <p>{preview.participant} · {preview.title} · {preview.description}</p>}
    {preview.applications.map(row => {
      const purchase = preview.purchases?.find(item => item.purchase_id === row.purchase_id);
      const first = preview.applications.find(item => item.purchase_id === row.purchase_id) === row;
      const actual = purchase?.amount_cents ?? Math.round(proposal.amount * 100);
      const marked = preview.rounding?.some(item => item.purchase_id === row.purchase_id);
      return <div key={row.purchase_id + "/" + row.installment_number}>
        <p>{purchase && purchase.description + " · "}Cuota {row.installment_number} · {row.due_date} · {formatMoney(row.amount_cents / 100)} · Pendiente {formatMoney(row.pending_after_cents / 100)}</p>
        {pending && first && !marked && row.covered_before_cents === 0 && actual !== row.assigned_cents &&
          <Button variant="secondary" disabled={busy} onClick={() => onRounding(row.purchase_id, row.installment_number)}>
            Marcar diferencia de redondeo
          </Button>}
      </div>;
    })}
    {preview.rounding?.map(item => <div key={item.purchase_id} className="space-y-1 text-amber-200">
      <p>Redondeo · {preview.purchases?.find(p => p.purchase_id === item.purchase_id)?.description ?? preview.description}</p>
      <p>Cuota {item.source_quota} · {formatMoney(item.scheduled_cents / 100)} → {formatMoney(item.actual_cents / 100)}</p>
      <p>Última cuota pendiente ({item.last_quota}) · {formatMoney(item.last_before_cents / 100)} → {formatMoney(item.last_after_cents / 100)}</p>
      {pending && <Button variant="secondary" disabled={busy} onClick={() => onRounding(item.purchase_id, null)}>Quitar ajuste</Button>}
    </div>)}
    {preview.issue && <p className="text-amber-200">{preview.issue}</p>}
    {status === "rejected" && !proposal.payment_id && <Button variant="secondary" disabled={busy} onClick={onReopen}>
      Reabrir propuesta
    </Button>}
    {pending && preview.duplicates.length > 0 && <div className="space-y-1 text-amber-200">
      <p>{duplicate ? "Ya existe un pago con esta referencia." : "Hay pagos coincidentes en la tarjeta."}</p>
      {preview.duplicates.map(item => <p key={item.id}>{item.date} · {formatMoney(item.amount)} · {item.route === "direct_card" ? "Directo" : "Desde cuenta"}</p>)}
      {!duplicate && <label className="flex gap-2">
        <input type="checkbox" disabled={busy} checked={distinct} onChange={event => setDistinct(event.target.checked)} />
        Confirmo que es otro pago
      </label>}
    </div>}
    {pending && <div className="flex flex-wrap gap-2">
      <Button disabled={busy || !!preview.issue || duplicate || (preview.duplicates.length > 0 && !distinct)}
        onClick={() => onDecision("approved", distinct)}>Aprobar pago directo y abono a TC</Button>
      <Button variant="secondary" disabled={busy} onClick={() => onDecision("rejected", false)}>Rechazar propuesta</Button>
    </div>}
  </article>;
}

export function OwnerProposals({ client, cases, accounts, reload, onClose }: {
  client: SupabaseClient; cases: SharedCase[]; accounts: SavingsAccount[]; reload: () => Promise<void>; onClose: () => void;
}) {
  const action = useAction();
  const [purchases, setPurchases] = useState<PurchaseProposal[]>([]);
  const [purchaseOffset, setPurchaseOffset] = useState(0);
  const [direct, setDirect] = useState<DirectProposal[]>([]);
  const [directOffset, setDirectOffset] = useState(0);
  const [rows, setRows] = useState<DotProposal[] | null>(null);
  const [spotify, setSpotify] = useState<SpotifyPending[]>([]);
  const [offset, setOffset] = useState(0);
  const [selected, setSelected] = useState<DotProposal | null>(null);
  const [request, setRequest] = useState(blankRequest);
  const [review, setReview] = useState<DotReview | null>(null);
  const [distinct, setDistinct] = useState(false);
  const [reason, setReason] = useState("");
  async function fetchPage(page: number) { const [next,monthly] = await Promise.all([listDotProposals(client,page),loadDotSpotify(client,true)]); setRows(next); setSpotify(monthly); setOffset(page); }
  async function fetchPurchases(page: number) {
    setPurchases(await listPurchaseProposals(client, page));
    setPurchaseOffset(page);
  }
  async function fetchDirect(page: number) {
    setDirect(await listDirectProposals(client, page));
    setDirectOffset(page);
  }
  async function reopenDirect(proposal: DirectProposal) {
    const next = await reopenDirectProposal(client, proposal);
    setDirect(current => current.map(item => item.id === next.id ? next : item));
    action.setMessage("Propuesta reabierta. Revisá el nuevo reparto y marcá el redondeo si corresponde antes de aprobar.");
  }
  async function reviewRounding(proposal: DirectProposal, purchaseId: string, source: number | null) {
    const next = await reviewDirectRounding(client, proposal, purchaseId, source);
    setDirect(current => current.map(item => item.id === next.id ? next : item));
    action.setMessage("Revisá la nueva versión de la misma propuesta antes de aprobar el pago.");
  }
  async function decideDirect(proposal: DirectProposal, decision: "approved" | "rejected", distinct: boolean) {
    const next = await decideDirectProposal(client, proposal, decision, distinct);
    setDirect(current => current.map(item => item.id === next.id ? next : item));
    if (next.status === "approved") {
      action.setMessage("Pago directo y abono a TC registrados.");
      await reload();
    } else if (next.status === "review_required") {
      action.setMessage("Cambió la propuesta. Revisá la nueva versión antes de aprobar.");
    } else {
      action.setMessage("Propuesta rechazada.");
    }
  }
  async function decidePurchase(proposal: PurchaseProposal, decision: "approved" | "rejected", distinct: boolean) {
    const next = await decidePurchaseProposal(client, proposal, decision, distinct);
    setPurchases(current => current.map(item => item.id === next.id ? next : item));
    if (next.status === "review_required") {
      action.setMessage("La propuesta cambió. Revisá la nueva versión antes de confirmar.");
    } else if (next.status === "rejected") {
      action.setMessage("Propuesta rechazada.");
    } else {
      if (next.state === "verified") action.setMessage("Compra registrada y verificada.");
      await reload();
    }
  }
  function select(proposal: DotProposal) { setSelected(proposal); setRequest(proposal.request); setReview(null); setDistinct(false); setReason(""); }
  async function finish(message: string) {
    setSelected(null); setReview(null); action.setMessage(message);
    try { await reload(); await fetchPage(offset); } catch { action.setMessage(message + ". Recargá el portal para actualizar la lista."); }
  }
  return <div className="space-y-4">
    <Button variant="secondary" onClick={onClose} disabled={action.busy}>Volver</Button>
    <section className={panel}>
      <h1 className="text-xl font-semibold">Propuestas de Dot</h1>
      <Button disabled={action.busy} onClick={() => action.run(async () => {
        await Promise.all([fetchPage(0), fetchPurchases(0), fetchDirect(0)]);
      })}>Consultar propuestas</Button>
      {(direct.length > 0 || directOffset > 0) && <div className="space-y-3">
        <h2 className="font-semibold">Pagos directos a TC</h2>
        {direct.map(proposal => <DirectPaymentSummary key={proposal.id + "/" + proposal.revision}
          onReopen={() => action.run(() => reopenDirect(proposal))}
          onRounding={(purchaseId, source) => action.run(() => reviewRounding(proposal, purchaseId, source))}
          proposal={proposal} busy={action.busy} onDecision={(decision, distinct) =>
            action.run(() => decideDirect(proposal, decision, distinct))} />)}
        {(directOffset > 0 || direct.length === 20) && <div className="flex gap-2">
          <Button variant="secondary" disabled={action.busy || !directOffset}
            onClick={() => action.run(() => fetchDirect(directOffset - 20))}>Pagos anteriores</Button>
          <Button variant="secondary" disabled={action.busy || direct.length < 20}
            onClick={() => action.run(() => fetchDirect(directOffset + 20))}>Más pagos</Button>
        </div>}
      </div>}
      {(purchases.length > 0 || purchaseOffset > 0) && <div className="space-y-3">
        <h2 className="font-semibold">Compras</h2>
        {purchases.map(proposal => <DotPurchaseSummary key={proposal.id + "/" + proposal.revision}
          proposal={proposal} busy={action.busy} onDecision={(decision, distinct) =>
            action.run(() => decidePurchase(proposal, decision, distinct))} />)}
        {(purchaseOffset > 0 || purchases.length === 20) && <div className="flex gap-2">
          <Button variant="secondary" disabled={action.busy || !purchaseOffset}
            onClick={() => action.run(() => fetchPurchases(purchaseOffset - 20))}>Compras anteriores</Button>
          <Button variant="secondary" disabled={action.busy || purchases.length < 20}
            onClick={() => action.run(() => fetchPurchases(purchaseOffset + 20))}>Más compras</Button>
        </div>}
      </div>}
      {rows?.map(row => <div key={row.id} className="rounded-lg bg-slate-950 p-3 space-y-1">
        <p>{row.request.p_payer_name} · {formatMoney(row.request.p_amount)} · {row.request.p_received_at} · {statuses[row.status]}</p>
        <p className="break-all text-sm text-slate-400">Referencia {row.reference}</p>
        {(row.request.p_spotify_targets ?? []).length > 0 && <p className="text-sm text-emerald-200">Spotify {formatMoney((row.request.p_spotify_targets ?? []).reduce((sum,t)=>sum+t.amount,0))} · Recordatorios {formatMoney(row.request.p_amount-(row.request.p_spotify_targets ?? []).reduce((sum,t)=>sum+t.amount,0))}</p>}
        {row.spotify_result?.map(item=><p key={item.member_id+item.billing_month} className="text-sm">Spotify · {item.name ?? item.member_id} · {item.billing_month} · {formatMoney(item.amount_cents/100)} aplicado</p>)}
        {row.resolution_note && <p>{row.resolution_note}</p>}
        {row.status === "pending" && <Button variant="secondary" disabled={action.busy} onClick={() => select(row)}>Revisar</Button>}
      </div>)}
      {rows?.length === 0 && !purchases.length && !direct.length && <p>No hay propuestas en esta página.</p>}
      <div className="flex gap-2"><Button variant="secondary" disabled={!offset || action.busy} onClick={() => action.run(() => fetchPage(offset - 20))}>Anterior</Button><Button variant="secondary" disabled={rows?.length !== 20 || action.busy} onClick={() => action.run(() => fetchPage(offset + 20))}>Siguiente</Button></div>
    </section>
    {selected && <section className={panel}>
      <h2 className="text-lg font-semibold">Revisar depósito {selected.reference}</h2>
      <p className="text-sm text-slate-400">La cuenta y referencia identifican el depósito. Podés modificar los demás datos.</p>
      <form className="space-y-3" onSubmit={e => { e.preventDefault(); void action.run(async () => {
        const next = await reviewDotProposal(client, selected, request);
        setSelected(next.proposal); setRequest(next.proposal.request); setReview(next); setDistinct(false);
      }); }}>
        <ProposalFields request={request} onChange={next => { setRequest(next); setReview(null); setDistinct(false); }} cases={cases} accounts={accounts} spotify={spotify} lockedAccount disabled={action.busy} />
        <Button type="submit" disabled={action.busy}>Guardar cambios y calcular reparto</Button>
      </form>
      {review && <div className="space-y-3 rounded-xl border border-blue-800 p-3">
        <h3 className="font-semibold">Propuesta calculada por el servidor</h3>
        {review.preview.spotify_cents !== undefined && <p>Depósito {formatMoney((review.preview.deposit_cents ?? 0)/100)} · Spotify {formatMoney(review.preview.spotify_cents/100)} · Recepción en Recordatorios {formatMoney(((review.preview.deposit_cents ?? 0)-review.preview.spotify_cents)/100)}</p>}
        <p>Asignación Recordatorios {formatMoney(review.preview.applied_cents / 100)} · Recuperación {formatMoney(review.preview.recovered_cents / 100)} · Remanente {formatMoney(review.preview.remaining_cents / 100)}</p>
        {review.preview.applications.map(row => <p key={row.purchase_id + row.participant_id + row.installment_number} className="rounded bg-slate-950 p-2">{labelTarget(cases, row)} · cuota {row.installment_number} · {row.due_date} · cubrir {formatMoney(row.amount_cents / 100)} · pendiente {formatMoney(row.pending_after_cents / 100)}</p>)}
        {review.preview.spotify_applications?.map(row=><p key={row.member_id+row.billing_month} className="rounded bg-slate-950 p-2">Spotify · {row.name} · {row.billing_month} · aplicar {formatMoney(row.amount_cents/100)} · pendiente {formatMoney((row.pending_after_cents ?? 0)/100)}</p>)}
        {review.preview.issues.map((issue, index) => <p key={index} className="text-amber-200">Requiere revisión: {issue.reason === "spotify_first_pending_changed" ? `La primera mensualidad Spotify cambió de ${issue.requested_month} a ${issue.current_first_month ?? "ninguna pendiente"}` : issue.reason === "spotify_amount_exceeds_pending" ? `El importe Spotify supera las cuotas pendientes en ${formatMoney((issue.excess_cents ?? 0)/100)}` : issue.reason} {issue.target && labelTarget(cases, issue.target)}</p>)}
        {review.duplicates.length > 0 && <div className="space-y-2 rounded-lg border border-amber-700 p-3">
          <p>Existen posibles coincidencias con ingresos o pagos anteriores. Revisá si corresponden a este depósito.</p>
          {review.duplicates.map(candidate => <div key={candidate.id} className="space-y-1"><p>{candidate.payer} · {candidate.date} · {formatMoney(candidate.amount)} {candidate.linked ? "· Ya vinculado" : ""}</p>
            <Button variant="secondary" disabled={action.busy || candidate.linked || !!review.proposal.request.p_spotify_targets?.length || candidate.kind === "spotify"} onClick={() => action.run(async () => {
              if (!window.confirm("¿Vincular este depósito al ingreso existente?")) return;
              await linkDotProposal(client, review.proposal, candidate); await finish("Depósito vinculado");
            })}>Vincular ingreso existente</Button></div>)}
          <label className="flex gap-2"><input type="checkbox" checked={distinct} onChange={e => setDistinct(e.target.checked)} /> Confirmo que se trata de otro depósito.</label>
        </div>}
        <Button disabled={action.busy || review.preview.status !== "ready" || (review.duplicates.length > 0 && !distinct)} onClick={() => action.run(async () => {
          const result = await approveDotProposal(client, review, distinct);
          if (result.status === "confirmed") { await finish("Depósito confirmado" + (result.receipt_id ? " · Recepción " + result.receipt_id : "") + (result.spotify_result?.length ? " · Spotify actualizado" : "")); return; }
          setDistinct(false);
          setReview({ ...review, preview: result.preview ?? review.preview, duplicates: result.duplicates ?? review.duplicates });
          action.setMessage("Los datos vigentes cambiaron o requieren conciliación. Revisá la propuesta actualizada antes de confirmar.");
        })}>Aprobar depósito y todas sus aplicaciones</Button>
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
