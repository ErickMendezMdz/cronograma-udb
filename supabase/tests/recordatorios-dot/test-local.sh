#!/usr/bin/env bash
# Auth y PostgREST reales, exclusivamente en un clúster local descartable.
set -euo pipefail
umask 077
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$script_dir/../../.." && pwd)
PG_BIN=${PG_BIN:-$(pg_config --bindir)}
: "${AUTH_BIN:?Definí AUTH_BIN con el binario local de GoTrue}"
: "${AUTH_MIGRATIONS:?Definí AUTH_MIGRATIONS con las migraciones de GoTrue}"
: "${POSTGREST_BIN:?Definí POSTGREST_BIN con el binario local de PostgREST}"
scratch=$(mktemp -d /tmp/dot-integration.XXXXXXXX)
data_dir="$scratch/data"; socket="$scratch/socket"; mkdir -m 700 "$socket"
read -r pg_port auth_port rest_port < <(python3 - <<'PY'
import socket
s=[]
for _ in range(3):
 x=socket.socket();x.bind(('127.0.0.1',0));s.append(x)
print(*(x.getsockname()[1] for x in s))
PY
)
pg() { local program=$1; shift; env -i PATH="$PG_BIN:/usr/bin:/bin" HOME="$scratch" LC_ALL=C LD_LIBRARY_PATH="${PG_LOCAL_LIBRARY_PATH:-}" "$PG_BIN/$program" "$@"; }
cleanup() {
 local result=$?
 for pid in "${rest_pid:-}" "${auth_pid:-}"; do if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi; done
 if pg pg_ctl -D "$data_dir" status >/dev/null 2>&1; then pg pg_ctl -D "$data_dir" -m fast -w stop >/dev/null || true; fi
 if ((result!=0)); then echo 'La prueba se detuvo; logs privados de diagnóstico en' "$scratch" >&2; else rm -rf -- "$scratch"; fi
 exit "$result"
}
trap cleanup EXIT
init=(-D "$data_dir" -U fixture_admin --auth=trust --no-locale -E UTF8)
if [[ -n ${PG_SHARE_DIR:-} ]]; then init+=(-L "$PG_SHARE_DIR"); fi
pg initdb "${init[@]}" >/dev/null
pg pg_ctl -D "$data_dir" -l "$scratch/postgres.log" -o "-h 127.0.0.1 -k '$socket' -p $pg_port -F -c unix_socket_permissions=0700" -w start >/dev/null
conn=(-h "$socket" -p "$pg_port" -U fixture_admin)
pg createdb "${conn[@]}" --maintenance-db postgres dot_probe
psql_local() { pg psql -X -q -v ON_ERROR_STOP=1 "${conn[@]}" -d dot_probe "$@"; }
actual=$(psql_local -At -c "select current_database()||'|'||current_setting('data_directory')||'|'||(inet_server_addr() is null)::text||'|'||(select count(*) from pg_tables where schemaname='public')")
[[ "$actual" == "dot_probe|$data_dir|true|0" ]]
echo 'Base ficticia verificada; servicios solo en loopback.'
psql_local <<'SQL'
create role postgres nologin;
create role anon nologin;
create role authenticated nologin;
create role service_role nologin;
create role authenticator login noinherit;
create role supabase_auth_admin login noinherit createrole;
grant anon,authenticated,service_role to authenticator;
grant create on database dot_probe to supabase_auth_admin;
create schema auth authorization supabase_auth_admin;
grant usage on schema auth to anon,authenticated;
grant usage on schema public to supabase_auth_admin,anon,authenticated;
alter default privileges in schema public grant all on tables to anon,authenticated;
SQL
jwt_secret=$(node -e 'process.stdout.write(require("node:crypto").randomBytes(48).toString("hex"))')
# Usar solo configuración ficticia, nunca cargar .env del proyecto.
export API_EXTERNAL_URL="http://127.0.0.1:$auth_port"
export GOTRUE_API_HOST=127.0.0.1 GOTRUE_API_PORT="$auth_port" GOTRUE_SITE_URL="http://127.0.0.1:$auth_port"
export GOTRUE_DB_DRIVER=postgres GOTRUE_DB_DATABASE_URL="postgres://supabase_auth_admin@127.0.0.1:$pg_port/dot_probe?sslmode=disable&search_path=auth"
export GOTRUE_DB_NAMESPACE=auth GOTRUE_DB_MIGRATIONS_PATH="$AUTH_MIGRATIONS"
export GOTRUE_JWT_SECRET="$jwt_secret" GOTRUE_JWT_ADMIN_ROLES=service_role GOTRUE_JWT_AUD=authenticated GOTRUE_JWT_DEFAULT_GROUP_NAME=authenticated GOTRUE_JWT_EXP=3600
export GOTRUE_EXTERNAL_EMAIL_ENABLED=true GOTRUE_MAILER_AUTOCONFIRM=true
export GOTRUE_HOOK_CUSTOM_ACCESS_TOKEN_ENABLED=true GOTRUE_HOOK_CUSTOM_ACCESS_TOKEN_URI=pg-functions://postgres/public/reminder_dot_access_token_hook
"$AUTH_BIN" migrate > "$scratch/auth-migrate.log" 2>&1
# El clúster alojado por Supabase proporciona estos helpers de JWT y permisos de referencia; emularlos en PostgreSQL local.
psql_local <<'SQL'
create or replace function auth.uid() returns uuid language sql stable as $$ select coalesce(nullif(current_setting('request.jwt.claim.sub',true),''),nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'sub')::uuid $$;
grant execute on function auth.uid() to public;
SQL
bash "$repo/supabase/release/preparar_migracion_pausada.sh" --editor > "$scratch/manual.sql"
psql_local -f "$scratch/manual.sql"
psql_local -f "$repo/supabase/release/recordatorios_reanudar_rpc.sql"
psql_local -f "$repo/supabase/recordatorios_dot.sql"
if [[ ${1:-} == "--spotify" ]]; then
  psql_local -f "$repo/supabase/spotify_family.sql"
  psql_local -f "$repo/supabase/pretty_salon.sql"
  psql_local -f "$repo/supabase/pretty_salon_settlements.sql"
  psql_local -f "$repo/supabase/pretty_salon_dot.sql"
  psql_local -f "$repo/supabase/pretty_salon_dot_estado.sql"
  psql_local -f "$repo/supabase/recordatorios_dot_spotify.sql"
fi
"$AUTH_BIN" serve > "$scratch/auth.log" 2>&1 & auth_pid=$!
PGRST_DB_URI="postgres://authenticator@127.0.0.1:$pg_port/dot_probe?sslmode=disable" PGRST_DB_SCHEMAS=public PGRST_DB_ANON_ROLE=anon PGRST_JWT_SECRET="$jwt_secret" PGRST_SERVER_HOST=127.0.0.1 PGRST_SERVER_PORT="$rest_port" "$POSTGREST_BIN" > "$scratch/rest.log" 2>&1 & rest_pid=$!
for port in "$auth_port" "$rest_port"; do
 for i in {1..60}; do if curl -s --max-time 1 -o /dev/null "http://127.0.0.1:$port/"; then break; fi; sleep 0.2; done
 curl -s --max-time 2 -o /dev/null "http://127.0.0.1:$port/"
done
node -e 'const fs=require("node:fs");const [dir,auth,rest,secret]=process.argv.slice(1);fs.writeFileSync(dir+"/config.json",JSON.stringify({authUrl:"http://127.0.0.1:"+auth,restUrl:"http://127.0.0.1:"+rest,jwtSecret:secret}),{mode:0o600})' "$scratch" "$auth_port" "$rest_port" "$jwt_secret"
node "$script_dir/test-auth.mjs" create "$scratch"
node "$script_dir/test-auth.mjs" fixtures "$scratch" > "$scratch/fixtures.sql"
psql_local -f "$scratch/fixtures.sql"
if [[ ${1:-} == "--spotify" ]]; then
  node "$script_dir/test-spotify.mjs" fixtures "$scratch" > "$scratch/spotify.sql"
  psql_local -f "$scratch/spotify.sql"
fi
psql_local -c "notify pgrst,'reload schema'"
sleep 1
node "$script_dir/test-auth.mjs" login "$scratch"
if [[ ${1:-} == "--spotify" ]]; then
  node "$script_dir/test-spotify.mjs" exercise "$scratch"
  [[ $(psql_local -At -c "select count(*) from reminder_dot_private.proposals where status='approved'") == 3 ]]
  [[ $(psql_local -At -c "select count(*) from public.reminder_payment_receipts") == 1 ]]
  [[ $(psql_local -At -c "select bool_and(amount=20) from public.reminder_payment_receipts") == t ]]
  [[ $(psql_local -At -c "select count(*) from public.reminder_card_applications") == 0 ]]
  echo 'Tres depósitos aprobados, una recepción de $20 y ninguna cobertura a TC.'
  exit 0
fi
node "$script_dir/test-auth.mjs" resume "$scratch"
[[ $(psql_local -At -c 'select count(*) from public.reminder_payment_receipts') == 2 ]]
[[ $(psql_local -At -c 'select count(*) from public.reminder_obligation_applications') == 2 ]]
psql_local -c 'update reminder_dot_private.identities set active=false'
node "$script_dir/test-auth.mjs" disabled "$scratch"
echo 'Prueba Dot y finanzas ficticias concluida.'
