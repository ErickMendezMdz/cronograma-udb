/* global supabase, dotProbeConfig */
(() => {
  'use strict';
  const byId = (id) => document.getElementById(id);
  const message = byId('message');
  const loginForm = byId('login-form');
  const draftForm = byId('draft-form');
  const loginButton = byId('login-button');
  const draftButton = byId('draft-button');
  const obligation = byId('obligation');
  const result = byId('result');
  const email = 'dot-probe@example.com';
  let rows = [];
  let busy = false;
  let session = null;

  if (!window.isSecureContext || !dotProbeConfig?.url || !dotProbeConfig?.publicKey) {
    message.textContent = 'La página necesita HTTPS y la configuración del proyecto ficticio.';
    loginButton.disabled = true;
    return;
  }

  const client = supabase.createClient(dotProbeConfig.url, dotProbeConfig.publicKey, {
    auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: false, storageKey: 'dot-probe-session-v1' },
  });
  const money = (cents) => new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' }).format(cents / 100);
  const clearData = () => {
    rows = [];
    obligation.replaceChildren();
    byId('obligations').hidden = true;
    result.hidden = true;
    byId('draft-id').textContent = '';
    byId('draft-status').textContent = '';
    byId('balance').textContent = '';
    draftButton.disabled = true;
  };
  function showLogin() {
    session = null;
    clearData();
    byId('login-panel').hidden = false;
    byId('session-panel').hidden = true;
    byId('session-state').textContent = '';
  }
  function showSession(current, label) {
    session = current;
    byId('login-panel').hidden = true;
    byId('session-panel').hidden = false;
    byId('session-state').textContent = `${label} · ${email}`;
  }
  function refreshButtons() {
    loginButton.disabled = busy;
    byId('consult').disabled = busy || !session;
    byId('refresh-session').disabled = busy || !session;
    byId('logout').disabled = busy || !session;
    draftButton.disabled = busy || !session || rows.length === 0;
  }
  async function run(action) {
    if (busy) return;
    busy = true;
    message.textContent = '';
    refreshButtons();
    try { await action(); }
    catch (error) { message.textContent = error?.message ?? 'No se pudo completar la prueba.'; }
    finally { busy = false; refreshButtons(); }
  }
  // La lectura local del claim solo controla la interfaz. Las RPC verifican permisos en Postgres.
  function isDot(current) {
    try {
      const part = current.access_token.split('.')[1].replace(/-/g, '+').replace(/_/g, '/');
      const role = JSON.parse(atob(part)).role;
      return current.user.email === email && role === 'dot_probe';
    } catch { return false; }
  }
  async function verifySession(current, label) {
    if (!current || !isDot(current)) {
      if (current) await client.auth.signOut({ scope: 'local' });
      showLogin();
      if (current) throw new Error('La sesión no corresponde a la cuenta restringida de prueba.');
      return;
    }
    const { data, error } = await client.auth.getUser();
    if (error || data.user?.email !== email) {
      showLogin();
      throw new Error('No se pudo verificar la sesión. Iniciá sesión nuevamente.');
    }
    showSession(current, label);
  }
  function showBalance() {
    const selected = rows.find((row) => row.obligation_id === obligation.value);
    byId('balance').textContent = selected ? `Pendiente: ${money(selected.pending_cents)}` : '';
  }

  loginForm.addEventListener('submit', (event) => {
    event.preventDefault();
    const passwordInput = byId('password');
    const password = passwordInput.value;
    passwordInput.value = '';
    void run(async () => {
      const { data, error } = await client.auth.signInWithPassword({ email, password });
      if (error) throw new Error('No se pudo iniciar sesión. Revisá la cuenta de prueba y la contraseña.');
      await verifySession(data.session, 'Sesión iniciada');
    });
  });
  byId('refresh-session').addEventListener('click', () => void run(async () => {
    const { data, error } = await client.auth.refreshSession();
    if (error) { showLogin(); throw new Error('No se pudo renovar la sesión.'); }
    await verifySession(data.session, 'Sesión renovada sin contraseña');
  }));
  byId('logout').addEventListener('click', () => void run(async () => {
    const { error } = await client.auth.signOut({ scope: 'local' });
    if (error) throw new Error('No se pudo cerrar la sesión.');
    showLogin();
  }));
  byId('consult').addEventListener('click', () => void run(async () => {
    clearData();
    const { data, error } = await client.rpc('dot_probe_obligations');
    if (error) throw new Error(`Consulta rechazada (${error.code || 'error'}).`);
    rows = Array.isArray(data) ? data : [];
    for (const row of rows) {
      const option = document.createElement('option');
      option.value = row.obligation_id;
      option.textContent = row.label;
      obligation.append(option);
    }
    byId('obligations').hidden = rows.length === 0;
    showBalance();
    message.textContent = rows.length ? 'Cuota consultada.' : 'No hay cuotas ficticias disponibles.';
  }));
  obligation.addEventListener('change', showBalance);
  draftForm.addEventListener('submit', (event) => {
    event.preventDefault();
    void run(async () => {
      result.hidden = true;
      const reference = byId('reference').value.trim();
      const amount = byId('amount').value;
      if (!/^\d+(?:\.\d{1,2})?$/.test(amount) || !reference) throw new Error('Revisá la referencia y el importe.');
      const [whole, fraction = ''] = amount.split('.');
      const cents = Number(whole) * 100 + Number(fraction.padEnd(2, '0'));
      const selected = rows.find((row) => row.obligation_id === obligation.value);
      if (!selected || !Number.isSafeInteger(cents) || cents <= 0 || cents > selected.pending_cents) throw new Error('El importe supera la cuota o no es válido.');
      const { data, error } = await client.rpc('dot_probe_submit', { p_reference: reference, p_obligation_id: selected.obligation_id, p_amount_cents: cents });
      if (error) throw new Error(`Borrador rechazado (${error.code || 'error'}). Revisá la referencia y el importe.`);
      byId('draft-status').textContent = data.status === 'approved' ? 'Borrador existente · aprobado por el propietario' : 'Borrador pendiente de aprobación';
      byId('draft-id').textContent = `ID: ${data.proposal_id}`;
      result.hidden = false;
    });
  });
  client.auth.onAuthStateChange((event, current) => {
    if (event === 'SIGNED_OUT') { showLogin(); refreshButtons(); }
    if (event === 'TOKEN_REFRESHED' && !busy && session && isDot(current)) showSession(current, 'Sesión renovada sin contraseña');
  });
  void run(async () => {
    const { data, error } = await client.auth.getSession();
    if (error) throw new Error('No se pudo recuperar la sesión.');
    await verifySession(data.session, 'Sesión recuperada');
  });
})();
