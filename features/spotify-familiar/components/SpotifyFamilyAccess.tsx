"use client";

import Link from "next/link";
import { useDotSession } from "@/lib/useDotSession";
import { SpotifyFamilyDashboard } from "./SpotifyFamilyDashboard";

export function SpotifyFamilyAccess() {
  const { restricted } = useDotSession();
  if (restricted === null) return <p className="p-5">Cargando sesión...</p>;
  if (restricted) return <section className="space-y-3 rounded-2xl border border-slate-700 bg-slate-900 p-5">
    <h2 className="text-xl font-semibold">Spotify Familiar · Dot</h2>
    <p>Consultá mensualidades y prepará depósitos combinados en la pantalla de propuestas.</p>
    <Link href="/prestamos" className="inline-flex rounded-xl bg-blue-500 px-4 py-2 font-semibold text-slate-950">Consultar y preparar propuestas</Link>
  </section>;
  return <SpotifyFamilyDashboard />;
}
