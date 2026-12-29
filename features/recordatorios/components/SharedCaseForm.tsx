"use client";

import { useState } from "react";
import { SharedPurchaseForm } from "@/features/recordatorios/components/SharedPurchaseForm";
import type { CreditCard, NewCaseInput, NewPurchaseInput, PreviewOpportunities } from "@/features/recordatorios/types";

type Props = {
  cards: CreditCard[];
  saving: boolean;
  preview: PreviewOpportunities;
  onSave: (input: NewCaseInput) => Promise<boolean>;
  onCancel: () => void;
};

const fieldClass = "mt-2 w-full rounded-xl border border-slate-700 bg-slate-950 px-3 py-3 text-base text-slate-100 outline-none focus:border-emerald-400 sm:text-sm";

export function SharedCaseForm({ cards, saving, preview, onSave, onCancel }: Props) {
  const [title, setTitle] = useState("");
  const [notes, setNotes] = useState("");
  const [names, setNames] = useState("Hermano 1\nHermano 2\nHermano 3\nHermano 4\nHermano 5\nHermano 6\nYo");

  async function submit(purchase: NewPurchaseInput) {
    const participantNames = names.split("\n").map((name) => name.trim()).filter(Boolean);
    if (!participantNames.length) {
      alert("Agregá al menos un responsable.");
      return false;
    }
    if (new Set(participantNames.map((name) => name.toLowerCase())).size !== participantNames.length) {
      alert("Los participantes deben tener nombres distintos.");
      return false;
    }
    const success = await onSave({ title, notes, participantNames, purchase });
    if (success) onCancel();
    return success;
  }

  return (
    <SharedPurchaseForm cards={cards} saving={saving} preview={preview} onSave={submit} onCancel={onCancel}>
      <h2 className="text-xl font-semibold text-slate-100">Nuevo caso compartido</h2>
      <div className="space-y-4">
        <label className="block"><span className="text-sm text-slate-400">Nombre de la causa</span><input className={fieldClass} value={title} onChange={(e) => setTitle(e.target.value)} placeholder="Medicinas de mamá" required /></label>
        <label className="block"><span className="text-sm text-slate-400">Participantes, uno por línea</span><textarea className={fieldClass} rows={8} value={names} onChange={(e) => setNames(e.target.value)} required /><span className="mt-2 block text-xs text-slate-500">Con una sola persona, le corresponde el 100 %. Incluye “Yo” solo si te corresponde una parte.</span></label>
        <label className="block"><span className="text-sm text-slate-400">Notas privadas del caso</span><textarea className={fieldClass} rows={2} value={notes} onChange={(e) => setNotes(e.target.value)} /></label>
      </div>
      <h3 className="font-semibold text-slate-100">Primera compra</h3>
    </SharedPurchaseForm>
  );
}
