"use client";

import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { getSupabaseBrowserClient, getSupabaseConfigError } from "@/lib/supabaseClient";
import { isSalonOnlyEmail } from "@/lib/moduleAccess";
import {
  addPurchase as addPurchaseRecord,
  closeCase as closeCaseRecord,
  createAccount as createAccountRecord,
  createAllocation as createAllocationRecord,
  createCard as createCardRecord,
  createPayment as createPaymentRecord,
  deleteSharedCase as deleteSharedCaseRecord,
  createSharedCase,
  deleteAccount as deleteAccountRecord,
  deleteCard as deleteCardRecord,
  deleteAllocation as deleteAllocationRecord,
  deleteParticipant as deleteParticipantRecord,
  deletePayment as deletePaymentRecord,
  deletePurchase as deletePurchaseRecord,
  loadReminderData,
  previewOpportunities as previewPurchaseCalendar,
  updateCard as updateCardRecord,
  updateAccount as updateAccountRecord,
  updatePayment as updatePaymentRecord,
  updateAllocation as updateAllocationRecord,
  updateParticipantName as updateParticipantNameRecord,
  updatePurchase as updatePurchaseRecord,
  updateSharedCase as updateSharedCaseRecord,
} from "@/features/recordatorios/services/remindersService";
import type {
  CreditCard,
  NewAllocationInput,
  NewCaseInput,
  NewPaymentInput,
  NewPurchaseInput,
  PreviewOpportunities,
  UpdatePaymentInput,
  SavingsAccount,
  SharedCase,
} from "@/features/recordatorios/types";

export function useSharedPurchases(historyCaseId: string | null = null) {
  const router = useRouter();
  const supabase = useMemo(() => getSupabaseBrowserClient(), []);
  const configError = useMemo(() => getSupabaseConfigError(), []);
  const [checking, setChecking] = useState(true);
  const [loading, setLoading] = useState(false);
  const [saving, setSaving] = useState(false);
  const [userId, setUserId] = useState<string | null>(null);
  const [email, setEmail] = useState<string | null>(null);
  const [cards, setCards] = useState<CreditCard[]>([]);
  const [accounts, setAccounts] = useState<SavingsAccount[]>([]);
  const [loadedCaseId, setLoadedCaseId] = useState<string | null>(null);
  const [cases, setCases] = useState<SharedCase[]>([]);
  const [error, setError] = useState<string | null>(null);
  const confirmingFinancialOperation = useRef(false);
  const reloadGeneration = useRef(0);

  const reload = useCallback(async (ownerId = userId) => {
    if (!supabase || !ownerId) return;
    const generation = ++reloadGeneration.current;
    setLoading(true);
    setError(null);
    const result = await loadReminderData(supabase, ownerId, true, historyCaseId);
    if (generation !== reloadGeneration.current) return;
    setLoading(false);
    if (result.error || !result.data) {
      setError(`${result.error?.message ?? "No se pudieron cargar los datos"}. Ejecuta supabase/recordatorios_compras.sql en Supabase.`);
      return;
    }
    setCards(result.data.cards);
    setAccounts(result.data.accounts);
    setCases(result.data.cases);
    setLoadedCaseId(historyCaseId);
  }, [supabase, userId, historyCaseId]);

  useEffect(() => {
    async function start() {
      if (!supabase) {
        setChecking(false);
        return;
      }
      const { data } = await supabase.auth.getSession();
      const session = data.session;
      if (!session) {
        router.replace("/login");
        return;
      }
      if (isSalonOnlyEmail(session.user.email)) {
        router.replace("/pretty-escritorio");
        return;
      }
      setUserId(session.user.id);
      setEmail(session.user.email ?? null);
      await reload(session.user.id);
      setChecking(false);
    }
    start();
  }, [reload, router, supabase]);

  const run = useCallback(async (operation: () => Promise<{ error: { message: string } | null }>) => {
    setSaving(true);
    const result = await operation();
    setSaving(false);
    if (result.error) {
      setError(result.error.message);
      return false;
    }
    await reload();
    return true;
  }, [reload]);

  const previewOpportunities = useCallback<PreviewOpportunities>((...args) => {
    if (!supabase) throw new Error("Configurá la conexión antes de calcular las fechas.");
    return previewPurchaseCalendar(supabase, ...args);
  }, [supabase]);

  const createCard = useCallback(async (input: Omit<CreditCard, "id" | "active">) => {
    if (!supabase || !userId) return false;
    return run(() => createCardRecord(supabase, userId, input));
  }, [run, supabase, userId]);

  const createAccount = useCallback(async (input: Omit<SavingsAccount, "id" | "active">) => {
    if (!supabase || !userId) return false;
    return run(() => createAccountRecord(supabase, userId, input));
  }, [run, supabase, userId]);

  const updateAccount = useCallback(async (accountId: string, input: Omit<SavingsAccount, "id" | "active">) => {
    if (!supabase || !userId) return false;
    return run(() => updateAccountRecord(supabase, userId, accountId, input));
  }, [run, supabase, userId]);

  const deleteAccount = useCallback(async (accountId: string) => {
    if (!supabase || !userId) return false;
    return run(() => deleteAccountRecord(supabase, userId, accountId));
  }, [run, supabase, userId]);

  const deleteCard = useCallback(async (cardId: string) => {
    if (!supabase || !userId) return false;
    return run(() => deleteCardRecord(supabase, userId, cardId));
  }, [run, supabase, userId]);

  const updateCard = useCallback(async (
    cardId: string,
    input: Omit<CreditCard, "id" | "active">
  ) => {
    if (!supabase || !userId) return false;
    return run(() => updateCardRecord(supabase, userId, cardId, input));
  }, [run, supabase, userId]);

  const createCase = useCallback(async (input: NewCaseInput) => {
    if (!supabase || !userId) return false;
    return run(() => createSharedCase(supabase, userId, input));
  }, [run, supabase, userId]);

  const addPurchase = useCallback(async (sharedCase: SharedCase, input: NewPurchaseInput) => {
    if (!supabase || !userId) return false;
    return run(() => addPurchaseRecord(supabase, userId, sharedCase, input));
  }, [run, supabase, userId]);

  const runFinancialOperation = useCallback(async (operation: () => Promise<{ error: { message: string } | null }>) => {
    if (confirmingFinancialOperation.current) return false;
    confirmingFinancialOperation.current = true;
    setSaving(true);
    setError(null);
    try {
      const result = await operation();
      if (result.error) {
        setError(`${result.error.message} Si se perdió la respuesta, reintentá con los mismos datos.`);
        return false;
      }
      try {
        await reload();
      } catch {
        setLoading(false);
        setError("La operación se confirmó, pero no se pudieron actualizar los datos. Recargá la página.");
      }
      return true;
    } catch {
      setError("No se pudo confirmar la operación. Reintentá con los mismos datos.");
      return false;
    } finally {
      confirmingFinancialOperation.current = false;
      setSaving(false);
    }
  }, [reload]);

  const createPayment = useCallback(async (input: NewPaymentInput) => {
    if (!supabase || !userId) return false;
    return runFinancialOperation(() => createPaymentRecord(supabase, userId, input));
  }, [runFinancialOperation, supabase, userId]);

  const updatePayment = useCallback(async (paymentId: string, input: UpdatePaymentInput) => {
    if (!supabase || !userId) return false;
    return runFinancialOperation(() => updatePaymentRecord(supabase, userId, paymentId, input));
  }, [runFinancialOperation, supabase, userId]);

  const createAllocation = useCallback(async (input: NewAllocationInput) => {
    if (!supabase || !userId) return false;
    return runFinancialOperation(() => createAllocationRecord(supabase, userId, input));
  }, [runFinancialOperation, supabase, userId]);

  const updateAllocation = useCallback(async (allocationId: string, input: NewAllocationInput) => {
    if (!supabase || !userId) return false;
    return runFinancialOperation(() => updateAllocationRecord(supabase, userId, allocationId, input));
  }, [runFinancialOperation, supabase, userId]);

  const deleteCase = useCallback(async (caseId: string) => {
    if (!supabase || !userId) return false;
    return run(() => deleteSharedCaseRecord(supabase, userId, caseId));
  }, [run, supabase, userId]);

  const deletePayment = useCallback(async (paymentId: string) => {
    if (!supabase || !userId) return false;
    return runFinancialOperation(() => deletePaymentRecord(supabase, userId, paymentId));
  }, [runFinancialOperation, supabase, userId]);

  const deleteAllocation = useCallback(async (allocationId: string) => {
    if (!supabase || !userId) return false;
    return runFinancialOperation(() => deleteAllocationRecord(supabase, userId, allocationId));
  }, [runFinancialOperation, supabase, userId]);

  const deletePurchase = useCallback(async (purchaseId: string) => {
    if (!supabase || !userId) return false;
    return run(() => deletePurchaseRecord(supabase, userId, purchaseId));
  }, [run, supabase, userId]);

  const updateCase = useCallback(async (
    caseId: string,
    title: string,
    notes: string
  ) => {
    if (!supabase || !userId) return false;
    return run(() => updateSharedCaseRecord(
      supabase,
      userId,
      caseId,
      title,
      notes
    ));
  }, [run, supabase, userId]);

  const updatePurchase = useCallback(async (
    sharedCase: SharedCase,
    purchaseId: string,
    input: NewPurchaseInput
  ) => {
    if (!supabase || !userId) return false;
    return run(() => updatePurchaseRecord(
      supabase,
      userId,
      sharedCase,
      purchaseId,
      input
    ));
  }, [run, supabase, userId]);

  const updateParticipantName = useCallback(async (
    participantId: string,
    name: string
  ) => {
    if (!supabase || !userId) return false;
    return run(() => updateParticipantNameRecord(
      supabase,
      userId,
      participantId,
      name
    ));
  }, [run, supabase, userId]);

  const deleteParticipant = useCallback(async (participantId: string) => {
    if (!supabase || !userId) return false;
    return run(() => deleteParticipantRecord(supabase, userId, participantId));
  }, [run, supabase, userId]);

  const toggleClosed = useCallback(async (sharedCase: SharedCase) => {
    if (!supabase || !userId) return false;
    return run(() => closeCaseRecord(supabase, userId, sharedCase.id, sharedCase.status === "active"));
  }, [run, supabase, userId]);

  const logout = useCallback(async () => {
    if (!supabase) return;
    await supabase.auth.signOut();
    router.replace("/login");
  }, [router, supabase]);

  return {
    checking, loading, saving, supabase, configError, email, userId, reload, loadedCaseId, cards, accounts,
    cases, error, setError, previewOpportunities, createCard, createAccount, updateCard, updateAccount,
    deleteCard, deleteAccount, createCase, addPurchase,
    createPayment, updatePayment, createAllocation, updateAllocation, deletePayment, deleteAllocation, deleteCase,
    deletePurchase, updateCase, updatePurchase, updateParticipantName,
    deleteParticipant, toggleClosed, logout,
  };
}
