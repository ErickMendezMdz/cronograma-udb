function parseEmailList(value: string | undefined) {
  return (value ?? "")
    .split(",")
    .map((email) => email.trim().toLowerCase())
    .filter(Boolean);
}

const salonOnlyEmails = new Set([
  ...parseEmailList(process.env.NEXT_PUBLIC_SALON_ONLY_EMAILS),
  ...parseEmailList(process.env.NEXT_PUBLIC_PRETTY_SALON_ONLY_EMAILS),
]);

export function isSalonOnlyEmail(email: string | null | undefined) {
  if (!email) return false;
  return salonOnlyEmails.has(email.trim().toLowerCase());
}

// El JWT solo elige la interfaz. PostgreSQL verifica el rol y la identidad.
export function isDotSession(session: { access_token: string } | null | undefined) {
  try {
    const payload = session?.access_token.split(".")[1];
    return !!payload && JSON.parse(atob(payload.replace(/-/g, "+").replace(/_/g, "/"))).role === "reminder_dot";
  } catch {
    return false;
  }
}
