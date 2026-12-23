// Revisión de una propuesta ficticia con el mismo login Supabase del portal.
import { createClient } from "@supabase/supabase-js";
import { createInterface } from "node:readline/promises";
import assert from "node:assert/strict";
const { DOT_PROBE_TEST_URL: url, DOT_PROBE_PUBLIC_KEY: key, DOT_PROBE_OWNER_PASSWORD: password } = process.env;
assert.match(url ?? "", /^https:\/\/[a-z0-9-]+\.supabase\.co\/?$/);
assert.ok(key && password, "Configurá la clave pública y contraseña ficticia de forma privada.");
if (!key.startsWith("sb_publishable_")) {
  const payload = JSON.parse(Buffer.from(key.split(".")[1] ?? "", "base64url").toString("utf8"));
  assert.equal(payload.role, "anon", "Solo se permite la clave pública del proyecto de prueba.");
}
const supabase = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } });
const { data: session, error } = await supabase.auth.signInWithPassword({ email: "erick-probe@example.com", password });
if (error) throw new Error(`No se pudo iniciar sesión ficticia: ${error.code ?? "error de Auth"}`);
assert.equal(session.user.email, "erick-probe@example.com");
const { data: rows, error: listError } = await supabase.rpc("dot_probe_owner_list");
if (listError) throw new Error(`No existe la prueba aislada o faltan permisos: ${listError.code}`);
console.table(rows);
const pending = rows.filter(row => row.status === "pending");
if (pending.length === 0) { console.log("No hay propuestas ficticias pendientes."); process.exit(0); }
const terminal = createInterface({ input: process.stdin, output: process.stdout });
try {
  const id = (await terminal.question("ID de la propuesta FICTICIA que querés aprobar (Enter para salir): ")).trim();
  if (!id) process.exitCode = 0;
  else {
    assert.ok(pending.some(row => row.proposal_id === id), "ID fuera de las propuestas pendientes.");
    const { data, error: approveError } = await supabase.rpc("dot_probe_owner_approve", { p_proposal_id: id });
    if (approveError) throw new Error(`La prueba no aprobó: ${approveError.code}`);
    console.log(data);
  }
} finally { terminal.close(); await supabase.auth.signOut(); }
