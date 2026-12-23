"use client";

import { useDotSession } from "@/lib/useDotSession";
import { PrettySalonDashboard } from "./PrettySalonDashboard";
import { PrettySalonDot } from "./PrettySalonDot";

export function PrettySalonAccess() {
  const { client, restricted } = useDotSession();
  if (restricted === null) return <p className="p-5">Cargando sesión...</p>;
  if (restricted && client) return <PrettySalonDot client={client} />;
  return <PrettySalonDashboard />;
}
