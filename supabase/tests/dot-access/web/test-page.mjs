// Solo comprueba la interfaz nueva con respuestas ficticias; las RPC y Auth tienen su propio ensayo.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';
const source = readFileSync(new URL('./app.js', import.meta.url), 'utf8');
const html = readFileSync(new URL('./index.html', import.meta.url), 'utf8');
const session = { user: { email: 'dot-probe@example.com' }, access_token: `x.${Buffer.from(JSON.stringify({ role: 'dot_probe' })).toString('base64url')}.x` };
class Element {
  constructor() { this.hidden = false; this.value = ''; this.textContent = ''; this.disabled = false; this.children = []; this.events = {}; }
  addEventListener(event, callback) { this.events[event] = callback; }
  replaceChildren() { this.children = []; this.value = ''; }
  append(element) { this.children.push(element); if (!this.value) this.value = element.value; }
  fire(name) { this.events[name]({ preventDefault() {} }); }
}
const elements = Object.fromEntries([...html.matchAll(/id="([\w-]+)"/g)].map((match) => [match[1], new Element()]));
const requests = [];
let stored = session;
let authEvent;
let passwordSeen = false;
let userChecked = false;
const client = {
  auth: {
    onAuthStateChange: (callback) => { authEvent = callback; },
    getSession: async () => ({ data: { session: stored }, error: null }),
    getUser: async () => { userChecked = true; return { data: { user: session.user }, error: null }; },
    signInWithPassword: async ({ email, password }) => { assert.equal(email, session.user.email); passwordSeen = Boolean(password); stored = session; return { data: { session }, error: null }; },
    refreshSession: async () => ({ data: { session }, error: null }),
    signOut: async () => { stored = null; authEvent('SIGNED_OUT', null); return { error: null }; },
  },
  rpc: async (name, payload) => {
    requests.push({ name, payload });
    if (name === 'dot_probe_obligations') return { data: [{ obligation_id: 'ficticia-1', label: 'Cuota ficticia A', pending_cents: 5000 }], error: null };
    assert.equal(name, 'dot_probe_submit');
    return { data: { status: 'pending', proposal_id: 'borrador-ficticio' }, error: null };
  },
};
runInNewContext(source, {
  window: { isSecureContext: true }, dotProbeConfig: { url: 'https://ficticio.supabase.co', publicKey: 'sb_publishable_fictitious' },
  supabase: { createClient: (url, key, options) => { assert.equal(options.auth.persistSession, true); assert.equal(options.auth.autoRefreshToken, true); return client; } },
  document: { getElementById: (id) => { assert.ok(elements[id], id); return elements[id]; }, createElement: () => new Element() },
  Intl, atob,
});
const settle = () => new Promise((resolve) => setImmediate(resolve));
await settle();
assert.equal(userChecked, true);
assert.equal(elements['session-panel'].hidden, false);
assert.match(elements['session-state'].textContent, /Sesión recuperada/);
assert.equal(elements['draft-button'].disabled, true);
elements.consult.fire('click');
await settle();
assert.match(elements.balance.textContent, /50\.00/);
elements.reference.value = 'FICTICIO-001'; elements.amount.value = '25.00';
elements['draft-form'].fire('submit');
await settle();
assert.equal(requests[1].payload.p_amount_cents, 2500);
assert.equal(requests[1].payload.p_obligation_id, 'ficticia-1');
assert.match(elements['draft-status'].textContent, /pendiente de aprobación/);
assert.match(elements['draft-id'].textContent, /borrador-ficticio/);
elements['refresh-session'].fire('click');
await settle();
assert.match(elements['session-state'].textContent, /renovada sin contraseña/);
elements.logout.fire('click');
await settle();
assert.equal(elements['session-panel'].hidden, true);
assert.equal(elements['result'].hidden, true);
elements.password.value = 'ficticio';
elements['login-form'].fire('submit');
await settle();
assert.equal(passwordSeen, true);
assert.equal(elements.password.value, '');
assert.match(elements['session-state'].textContent, /Sesión iniciada/);
assert.ok(requests.every(({ name }) => ['dot_probe_obligations', 'dot_probe_submit'].includes(name)));
console.log('Página: recuperación, consulta, borrador, renovación y cierre verificados con respuestas ficticias. Sin RPC de aprobación.');
