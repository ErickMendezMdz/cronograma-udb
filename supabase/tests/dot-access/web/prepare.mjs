// Crea un paquete estático fuera del repositorio con solo el SDK existente y credencial pública.
import { readFileSync, writeFileSync, copyFileSync, mkdtempSync } from 'node:fs';
import { createRequire } from 'node:module';
import { createInterface } from 'node:readline/promises';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import assert from 'node:assert/strict';
const dir = dirname(fileURLToPath(import.meta.url));
const rl = createInterface({ input: process.stdin, output: process.stdout });
let url;
let key;
try {
  url = (process.env.DOT_PROBE_TEST_URL || await rl.question('URL HTTPS del proyecto Supabase FICTICIO: ')).trim().replace(/\/$/, '');
  key = (process.env.DOT_PROBE_PUBLIC_KEY || await rl.question('Clave pública (publishable o anon) del proyecto FICTICIO: ')).trim();
} finally { rl.close(); }
assert.ok(/^https:\/\/[a-z0-9-]+\.supabase\.co$/.test(url), 'Se requiere una URL HTTPS de Supabase.');
const ref = new URL(url).hostname.split('.')[0];
if (!key.startsWith('sb_publishable_')) {
  let claims;
  try { claims = JSON.parse(Buffer.from(key.split('.')[1] || '', 'base64url').toString('utf8')); } catch { throw new Error('Se requiere una clave pública válida.'); }
  assert.ok(claims.role === 'anon' && claims.ref === ref, 'Solo una clave anon del proyecto indicado.');
}
assert.ok(/^[A-Za-z0-9_.-]+$/.test(key), 'Formato de clave pública inválido.');
const require = createRequire(import.meta.url);
const sdk = join(dirname(require.resolve('@supabase/supabase-js/package.json')), 'dist/umd/supabase.js');
const out = mkdtempSync('/tmp/dot-probe-web.');
for (const file of ['index.html', 'style.css', 'app.js']) copyFileSync(join(dir, file), join(out, file));
copyFileSync(sdk, join(out, 'supabase.js'));
writeFileSync(join(out, 'config.js'), `window.dotProbeConfig = ${JSON.stringify({ url, publicKey: key })};\n`);
writeFileSync(join(out, 'vercel.json'), JSON.stringify({ headers: [{ source: '/(.*)', headers: [
  { key: 'Content-Security-Policy', value: `default-src 'self'; connect-src 'self' ${url}; script-src 'self'; style-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'` },
  { key: 'Referrer-Policy', value: 'no-referrer' }, { key: 'X-Content-Type-Options', value: 'nosniff' },
  { key: 'X-Robots-Tag', value: 'noindex, nofollow' }, { key: 'Cache-Control', value: 'no-store' },
] }] }, null, 2) + '\n');
const files = ['index.html', 'style.css', 'app.js', 'supabase.js', 'config.js', 'vercel.json'];
assert.ok(files.every((file) => readFileSync(join(out, file)).length > 0));
console.log(`Carpeta estática lista para Vercel Drop: ${out}`);
