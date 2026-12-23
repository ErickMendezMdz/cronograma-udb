"use client";
import { useEffect, useMemo, useState } from "react";
import { getSupabaseBrowserClient } from "@/lib/supabaseClient";
import { isDotSession } from "@/lib/moduleAccess";

export function useDotSession() {
  const client = useMemo(() => getSupabaseBrowserClient(), []);
  const [restricted, setRestricted] = useState<boolean | null>(null);
  useEffect(() => {
    if (!client) return;
    const { data } = client.auth.onAuthStateChange((_event, session) => setRestricted(isDotSession(session)));
    return () => data.subscription.unsubscribe();
  }, [client]);
  return { client, restricted: client ? restricted : false };
}
