import type { SupabaseClient } from "@supabase/supabase-js";

export type SalonDotRequest = Record<string, string | number>;

// El servidor valida los campos y las reglas de cada movimiento.
export function parseSalonDotRequest(text: string): SalonDotRequest {
  let value: unknown;
  try {
    value = JSON.parse(text);
  } catch {
    throw new Error("Ingresá un objeto JSON válido.");
  }
  if (!value || typeof value !== "object" || Array.isArray(value) ||
      Object.values(value).some(item => typeof item !== "string" &&
        (typeof item !== "number" || !Number.isFinite(item)))) {
    throw new Error("Ingresá un único movimiento con valores de texto o número.");
  }
  return value as SalonDotRequest;
}
export type SalonDotPreview = {
  status: "ready";
  request: SalonDotRequest;
  target?: Record<string, string | number>;
  pending_expenses_before?: number;
  pending_expenses_after?: number;
};
export type SalonDotResult = {
  status: "registered" | "review_required";
  movement_id?: string;
  operation_id?: string;
  summary?: SalonDotPreview;
  preview?: SalonDotPreview;
};
export type SalonDotLookup = {
  pending_expenses: number;
  pending_income: { id: string; transaction_date: string; concept: string; contact: string; amount: number; category: string; payment_method: string }[];
};
export class SalonDotRpcError extends Error {
  constructor(message: string, readonly code: string) { super(message); }
}

async function rpc<T>(client: SupabaseClient, name: string, args: Record<string, unknown>) {
  const { data, error } = await client.rpc(name, args);
  if (error) throw new SalonDotRpcError(error.message, error.code);
  return data as T;
}
export const lookupSalonDot = (client: SupabaseClient, query: string) =>
  rpc<SalonDotLookup>(client, "pretty_salon_dot_lookup", { p_query: query });
export const previewSalonDot = (client: SupabaseClient, request: SalonDotRequest) =>
  rpc<SalonDotPreview>(client, "pretty_salon_dot_preview", { p_request: request });
export const registerSalonDot = (client: SupabaseClient, operationId: string, preview: SalonDotPreview) =>
  rpc<SalonDotResult>(client, "pretty_salon_dot_register", {
    p_operation_id: operationId, p_request: preview.request, p_expected_preview: preview,
  });
export const resultSalonDot = (client: SupabaseClient, operationId: string) =>
  rpc<SalonDotResult | null>(client, "pretty_salon_dot_result", { p_operation_id: operationId });
