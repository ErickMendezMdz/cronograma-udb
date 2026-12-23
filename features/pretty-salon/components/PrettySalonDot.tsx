"use client";

import { useRef, useState } from "react";
import type { SupabaseClient } from "@supabase/supabase-js";
import Link from "next/link";
import { Button } from "@/components/ui/Button";
import { incomeCategories, expenseCategories, incomePaymentMethods, expensePaymentMethods, cashMovementMethods, expenseSettlementMethods } from "../constants";
import { money } from "../utils";
import { lookupSalonDot, parseCompactSalonDotRequest, matchesConfirmedSalonTarget, sameSalonDotRequest, previewSalonDot, registerSalonDot, resultSalonDot, SalonDotRpcError, type SalonDotRequest, type SalonDotPreview, type SalonDotLookup, type SalonDotResult } from "../services/prettySalonDotService";

const types = { income: "Ingreso", expense: "Gasto", transfer: "Traslado", expense_payment: "Abono a gastos pendientes", borrow: "Préstamo retirado", repay: "Reposición", collect: "Cobro de ingreso pendiente" };
type Kind = keyof typeof types;
const labels: Record<string, string> = {
  kind: "Tipo", date: "Fecha", amount: "Monto", concept: "Concepto", category: "Categoría",
  method: "Medio", status: "Estado", contact: "Cliente o proveedor", notes: "Notas",
  from_method: "Desde", to_method: "Hacia", borrower: "Responsable", transaction_id: "ID del ingreso",
};
const field = "block w-full rounded-lg border border-slate-600 bg-slate-950 p-2 text-white";
type Pending = { operationId: string; preview: SalonDotPreview; attempted: boolean };

export function PrettySalonDot({ client }: { client: SupabaseClient }) {
  const [inputMode, setInputMode] = useState<"compact" | "fields">("compact");
  const [compact, setCompact] = useState("");
  const [kind, setKind] = useState<Kind | "">("");
  const [fields, setFields] = useState<Record<string, string>>({});
  const [lookup, setLookup] = useState<SalonDotLookup | null>(null);
  const [query, setQuery] = useState("");
  const [pending, setPending] = useState<Pending | null>(null);
  const [result, setResult] = useState<SalonDotResult | null>(null);
  const [operationId, setOperationId] = useState("");
  const [message, setMessage] = useState("");
  const [busy, setBusy] = useState(false);
  const running = useRef(false);

  async function run(action: () => Promise<void>) {
    if (running.current) return;
    running.current = true; setBusy(true); setMessage("");
    try { await action(); } catch (error) { setMessage(error instanceof Error ? error.message : "Error de conexión. Consultá el resultado antes de repetir."); }
    finally { running.current = false; setBusy(false); }
  }
  async function storageKey() {
    const { data } = await client.auth.getSession();
    if (!data.session) throw new Error("Sesión no disponible.");
    return "pretty-salon-dot-pending:" + data.session.user.id;
  }
  async function save(value: Pending | null) {
    const key = await storageKey();
    if (value) localStorage.setItem(key, JSON.stringify(value));
    else localStorage.removeItem(key);
    setPending(value);
  }
  async function prepareMovement(request: SalonDotRequest) {
    if (localStorage.getItem(await storageKey())) throw new Error("Hay una operación guardada. Recuperala antes de preparar otra.");
    const preview = await previewSalonDot(client, request);
    const next = { operationId: crypto.randomUUID(), preview, attempted: false };
    await save(next); setOperationId(next.operationId); setResult(null);
    return next;
  }
  function resultMessage(verified: SalonDotResult | null) {
    if (!verified) return "No se encontró una operación confirmada.";
    if (!Object.hasOwn(verified, "current_movement") || (verified.status === "registered" && !verified.current_movement)) {
      return "El servidor todavía no confirmó el estado actual. Conservá la clave.";
    }
    if (verified.status === "deleted") return "Movimiento eliminado manualmente. La operación histórica se conserva. Un nuevo registro requiere otra aprobación y clave.";
    if (verified.status === "modified") return verified.state_reason === "scope_changed"
      ? "El movimiento fue modificado y ya está fuera del alcance autorizado. La operación original no se repite."
      : "Movimiento modificado desde el flujo manual. Revisá el estado actual; la operación original no se repite.";
    return "Movimiento vigente y verificado en el servidor.";
  }
  async function confirmMovement(operation: Pending) {
    const next = { ...operation, attempted: true }; await save(next);
    let response: SalonDotResult;
    try {
      response = await registerSalonDot(client, next.operationId, next.preview);
    } catch (error) {
      // Una respuesta SQL de validación es un rechazo definitivo; una pérdida de red conserva la clave.
      if (error instanceof SalonDotRpcError && ["22023", "PT409", "42501", "22007", "22P02"].includes(error.code)) {
        const verified = await resultSalonDot(client, next.operationId);
        if (!verified) await save({ ...next, attempted: false });
      }
      throw error;
    }
    if (response.status === "review_required" && response.preview) {
      await save({ ...next, preview: response.preview, attempted: false }); setMessage("El resumen cambió. Pedí una nueva confirmación."); return;
    }
    const verified = await resultSalonDot(client, next.operationId);
    if (!verified || verified.movement_id !== response.movement_id || !Object.hasOwn(verified, "current_movement") || (verified.status === "registered" && !verified.current_movement)) throw new Error("Resultado aún sin verificar. Conservá la clave.");
    setResult(verified); await save(null); resetDraft(); setMessage(resultMessage(verified));
  }
  async function submitCompact() {
    const { request, confirmedTarget } = parseCompactSalonDotRequest(compact);
    const saved = localStorage.getItem(await storageKey());
    if (saved) {
      const operation = JSON.parse(saved) as Pending;
      setPending(operation); setOperationId(operation.operationId);
      if (operation.attempted && sameSalonDotRequest(operation.preview.request, request)) {
        await confirmMovement(operation);
      } else {
        setMessage("Hay una operación guardada. Revisá su resumen antes de continuar.");
      }
      return;
    }
    const operation = await prepareMovement(request);
    if (!matchesConfirmedSalonTarget(operation.preview, confirmedTarget)) {
      setMessage("Revisá el ingreso vigente y pedí una nueva confirmación en el chat.");
      return;
    }
    await confirmMovement(operation);
  }
  function resetDraft() {
    setFields({});
    setCompact("");
    setKind("");
  }
  function selectMode(mode: "compact" | "fields") {
    if (mode === inputMode) return;
    try {
      if (mode === "fields" && compact.trim()) {
        const { kind: nextKind, ...rest } = parseCompactSalonDotRequest(compact).request;
        if (typeof nextKind !== "string" || !Object.hasOwn(types, nextKind)) throw new Error("Seleccioná un tipo válido antes de cambiar a campos.");
        setKind(nextKind as Kind);
        setFields(Object.fromEntries(Object.entries(rest).map(([key, value]) => [key, String(value)])));
      } else if (mode === "compact") {
        if (!kind) setCompact("");
        else {
          const values: SalonDotRequest = { kind, ...fields };
          if (fields.amount?.trim()) {
            const amount = Number(fields.amount);
            if (Number.isFinite(amount)) values.amount = amount;
          }
          setCompact(JSON.stringify(values, null, 2));
        }
      }
      setInputMode(mode);
      setMessage("");
    } catch (error) {
      setMessage(error instanceof Error ? error.message : "Revisá los datos.");
    }
  }
  function update(name: string, value: string) { setFields(current => ({ ...current, [name]: value })); }
  function input(name: string, options?: readonly string[], optional = false) {
    return <label key={name}>{labels[name]}{optional ? " (vacío si no aplica)" : ""}
      {options ? <select className={field} required value={fields[name] ?? ""} onChange={e => update(name, e.target.value)}>
        <option value="">Elegir</option>{options.map(value => <option key={value} value={value}>{value === "paid" ? "Pagado" : value === "pending" ? "Pendiente" : value}</option>)}
      </select> : <input className={field} required={!optional} type={name === "date" ? "date" : name === "amount" ? "number" : "text"} min={name === "amount" ? "0.01" : undefined} step={name === "amount" ? "0.01" : undefined} value={fields[name] ?? ""} onChange={e => update(name, e.target.value)} />}
    </label>;
  }
  function request(): SalonDotRequest {
    if (!kind) throw new Error("Seleccioná el tipo de movimiento.");
    const common = { kind, date: fields.date ?? "" };
    if (kind === "collect") return { ...common, method: fields.method ?? "", transaction_id: fields.transaction_id ?? "" };
    const base = { ...common, amount: Number(fields.amount), notes: fields.notes ?? "" };
    if (kind === "transfer") return { ...base, from_method: fields.from_method ?? "", to_method: fields.to_method ?? "" };
    const payment = { ...base, method: fields.method ?? "" };
    if (kind === "borrow" || kind === "repay") return { ...payment, borrower: fields.borrower ?? "" };
    if (kind === "expense_payment") return payment;
    return { ...payment, concept: fields.concept ?? "", category: fields.category ?? "", status: fields.status ?? "", contact: fields.contact ?? "" };
  }
  const transaction = kind === "income" || kind === "expense";
  return <main className="mx-auto max-w-4xl space-y-5 p-5 text-slate-100">
    <div className="flex flex-wrap items-center justify-between gap-3"><h1 className="text-2xl font-semibold">Pretty Salon · Dot</h1><Link className="underline" href="/prestamos">Recordatorios</Link></div>
    <p>Prepará un movimiento a la vez. Solicitá la confirmación explícita de Erick en su chat antes de registrar.</p>
    <section className="space-y-3 rounded-xl border border-slate-700 p-4">
      <h2 className="font-semibold">Consultar pendientes</h2>
      <label>Buscar ingreso pendiente por concepto, cliente o ID<input className={field} value={query} onChange={e => setQuery(e.target.value)} /></label>
      <Button disabled={busy} onClick={() => run(async () => setLookup(await lookupSalonDot(client, query)))}>Consultar</Button>
      {lookup && <><p>Gastos pendientes en total {money.format(lookup.pending_expenses)}</p>
        {lookup.pending_income.map(row => <article key={row.id} className="rounded-lg bg-slate-900 p-2">
          <p>{row.transaction_date} · {row.concept} · {row.contact || "Sin contacto"} · {money.format(row.amount)}</p>
          <p className="text-sm">{row.category} · {row.payment_method} · {row.id}</p>
          <Button variant="secondary" disabled={busy || !!pending} onClick={() => { setKind("collect"); setFields({ transaction_id: row.id }); setCompact(JSON.stringify({ kind: "collect", transaction_id: row.id, confirmed_target: { id: row.id, date: row.transaction_date, concept: row.concept, category: row.category, contact: row.contact, amount: row.amount, method: row.payment_method } }, null, 2)); }}>Seleccionar ingreso</Button>
        </article>)}
        {lookup.pending_income.length === 25 && <p>Se muestran hasta 25 coincidencias. Refiná la búsqueda.</p>}
      </>}
    </section>
    <section className="space-y-3 rounded-xl border border-slate-700 p-4">
      <Button variant="secondary" disabled={busy || !!pending} onClick={() => run(async () => {
        const saved = localStorage.getItem(await storageKey());
        if (!saved) { setMessage("No hay operación guardada."); return; }
        const next = JSON.parse(saved) as Pending; setPending(next); setOperationId(next.operationId);
      })}>Recuperar operación pendiente</Button>
      {!pending && <>
        <h2 className="font-semibold">Preparar movimiento</h2>
        <div className="flex flex-wrap gap-2" role="group" aria-label="Modo de captura">
          <Button variant={inputMode === "compact" ? "primary" : "secondary"} disabled={busy} onClick={() => selectMode("compact")}>Entrada compacta</Button>
          <Button variant={inputMode === "fields" ? "primary" : "secondary"} disabled={busy} onClick={() => selectMode("fields")}>Campos individuales</Button>
        </div>
        {inputMode === "compact" ? <form className="space-y-3" onSubmit={e => {
          e.preventDefault(); void run(submitCompact);
        }}>
          <label>Datos del movimiento (JSON)
            <textarea className={field + " min-h-44 font-mono text-sm"} required value={compact}
              onChange={e => setCompact(e.target.value)} disabled={busy}
              placeholder={'{"kind":"income","date":"AAAA-MM-DD","amount":25,"concept":"Servicio","category":"Servicios","method":"Efectivo","status":"paid","contact":"","notes":""}'} />
          </label>
          <details className="text-sm text-slate-400">
            <summary>Campos admitidos por tipo</summary>
            <ul className="mt-2 space-y-1 break-words">
              <li>income / expense: kind, date, amount, concept, category, method, status, contact, notes</li>
              <li>transfer: kind, date, amount, from_method, to_method, notes</li>
              <li>expense_payment: kind, date, amount, method, notes</li>
              <li>borrow / repay: kind, date, amount, method, borrower, notes</li>
              <li>collect: kind, date, method, transaction_id, confirmed_target (id, date, concept, category, contact, amount, method del ingreso consultado)</li>
            </ul>
            <p className="mt-2">Monto numérico, fecha AAAA-MM-DD, estado paid o pending. Indicá los campos opcionales como texto vacío cuando corresponda.</p>
          </details>
          <p className="text-sm text-slate-400">Usá este botón únicamente después de que Erick haya confirmado los datos en el chat.</p>
          <Button type="submit" disabled={busy || !compact.trim()}>Validar, registrar y verificar movimiento confirmado</Button>
        </form> : <form className="space-y-3" onSubmit={e => {
          e.preventDefault(); void run(async () => { await prepareMovement(request()); });
        }}>
        <label>Tipo<select className={field} value={kind} onChange={e => { setKind(e.target.value as Kind | ""); setFields({}); }}><option value="">Elegir</option>{Object.entries(types).map(([value, label]) => <option key={value} value={value}>{label}</option>)}</select></label>
        {input("date")}{kind !== "collect" && input("amount")}
        {transaction && <>{input("concept")}{input("category", kind === "income" ? incomeCategories : expenseCategories)}{input("status", ["paid", "pending"])}{input("contact", undefined, true)}</>}
        {kind === "transfer" ? <>{input("from_method", cashMovementMethods)}{input("to_method", cashMovementMethods)}</> :
          input("method", kind === "income" ? incomePaymentMethods : kind === "expense" ? expensePaymentMethods : kind === "expense_payment" ? expenseSettlementMethods : cashMovementMethods)}
        {(kind === "borrow" || kind === "repay") && input("borrower")}
        {kind === "collect" ? input("transaction_id") : input("notes", undefined, true)}
        <Button type="submit" disabled={busy || !kind}>Revisar movimiento</Button>
      </form>}
      </>}
      {pending && <>
        <h2 className="font-semibold">Resumen para confirmar en el chat</h2>
        <dl className="space-y-1">{Object.entries(pending.preview.request).map(([key, value]) => <div key={key}><dt className="inline text-slate-400">{labels[key] ?? key} </dt><dd className="inline">{key === "kind" ? types[value as Kind] : key === "amount" ? money.format(Number(value)) : String(value) || "Sin dato opcional"}</dd></div>)}</dl>
        {pending.preview.target && <div><p>Ingreso seleccionado</p><pre className="whitespace-pre-wrap break-all">{JSON.stringify(pending.preview.target, null, 2)}</pre></div>}
        {pending.preview.pending_expenses_before !== undefined && <p>Gastos pendientes {money.format(pending.preview.pending_expenses_before)} → {money.format(pending.preview.pending_expenses_after ?? 0)}</p>}
        <p className="break-all text-sm">Clave de operación {pending.operationId}</p>
        {pending.attempted && <p>Hubo un intento de registro. Consultá el resultado o reintentá con esta misma clave.</p>}
        <div className="flex flex-wrap gap-2">
          <Button disabled={busy} onClick={() => run(() => confirmMovement(pending))}>{pending.attempted ? "Reintentar mismo registro" : "Registrar movimiento confirmado en el chat"}</Button>
          <Button variant="secondary" disabled={busy || pending.attempted} onClick={() => run(async () => {
            const { kind: nextKind, ...rest } = pending.preview.request;
            setKind(nextKind as Kind); setFields(Object.fromEntries(Object.entries(rest).map(([k, v]) => [k, String(v)]))); setCompact(JSON.stringify(pending.preview.request, null, 2)); await save(null);
          })}>Corregir</Button>
          <Button variant="secondary" disabled={busy || pending.attempted} onClick={() => run(async () => { await save(null); resetDraft(); setMessage("Propuesta cancelada."); })}>Cancelar</Button>
        </div>
      </>}
      <label>Clave de operación para verificar<input className={field} value={operationId} onChange={e => setOperationId(e.target.value)} /></label>
      <Button variant="secondary" disabled={busy || !operationId} onClick={() => run(async () => {
        const verified = await resultSalonDot(client, operationId); setResult(verified);
        if (verified && Object.hasOwn(verified, "current_movement") && (verified.status !== "registered" || verified.current_movement) && pending?.operationId === operationId) { await save(null); resetDraft(); }
        setMessage(resultMessage(verified));
      })}>Verificar registro</Button>
      {result && <pre className="whitespace-pre-wrap break-all rounded bg-slate-900 p-3">{JSON.stringify(result, null, 2)}</pre>}
      {message && <p role="status">{message}</p>}
    </section>
  </main>;
}
