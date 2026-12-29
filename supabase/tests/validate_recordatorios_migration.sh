#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
if [[ -z ${PG_BIN:-} ]]; then
  if command -v pg_config >/dev/null; then
    PG_BIN=$(pg_config --bindir)
  elif command -v initdb >/dev/null; then
    PG_BIN=$(dirname -- "$(command -v initdb)")
  else
    echo 'Faltan los binarios de PostgreSQL. Definí PG_BIN con su directorio bin.' >&2
    exit 1
  fi
fi
for program in initdb pg_ctl postgres createdb psql; do
  if [[ ! -x "$PG_BIN/$program" ]]; then
    echo "Falta $PG_BIN/$program" >&2
    exit 1
  fi
done

scratch=$(mktemp -d /tmp/recordatorios-db.XXXXXXXX)
socket_dir="$scratch/socket"
data_dir="$scratch/data"
database=recordatorios_validation
port=55432
mkdir -m 700 "$socket_dir"

# No se heredan PGHOST, PGSERVICE, PGPASSWORD, DATABASE_URL ni archivos de configuración de usuario.
pg() {
  local program=$1
  shift
  env -i PATH="$PG_BIN:/usr/bin:/bin" HOME="$scratch" LC_ALL=C \
    LD_LIBRARY_PATH="${PG_LOCAL_LIBRARY_PATH:-}" "$PG_BIN/$program" "$@"
}

cleanup() {
  local result=$?
  if pg pg_ctl -D "$data_dir" status >/dev/null 2>&1; then
    if ! pg pg_ctl -D "$data_dir" -m immediate -w stop >/dev/null; then
      echo "No se pudo detener el clúster temporal: $scratch" >&2
      exit 1
    fi
  fi
  if (( result != 0 )) && [[ -f "$scratch/postgres.log" ]]; then
    tail -25 "$scratch/postgres.log" >&2
  fi
  rm -rf -- "$scratch"
  exit "$result"
}
trap cleanup EXIT

init_args=(-D "$data_dir" -U fixture_admin --auth=trust --no-locale -E UTF8)
if [[ -n ${PG_SHARE_DIR:-} ]]; then
  init_args+=(-L "$PG_SHARE_DIR")
fi
pg initdb "${init_args[@]}" >/dev/null
pg pg_ctl -D "$data_dir" -l "$scratch/postgres.log" \
  -o "-h '' -k '$socket_dir' -p $port -F -c unix_socket_permissions=0700 -c jit=off" -w start
pg pg_ctl -D "$data_dir" status
[[ -S "$socket_dir/.s.PGSQL.$port" ]]

connection=(-h "$socket_dir" -p "$port" -U fixture_admin)
pg createdb "${connection[@]}" --maintenance-db postgres "$database"

# El socket pertenece al clúster recién creado; la primera consulta confirma el destino vacío.
actual=$(pg psql -X "${connection[@]}" -d "$database" -v ON_ERROR_STOP=1 -At -F '|' -c \
  "select current_database(), current_user, current_setting('data_directory'), inet_server_addr() is null, (select count(*) from pg_tables where schemaname='public'), current_setting('listen_addresses') = ''")
expected="$database|fixture_admin|$data_dir|t|0|t"
if [[ "$actual" != "$expected" ]]; then
  echo 'Destino inesperado o base no vacía. Se cancela la prueba.' >&2
  exit 1
fi
echo "Destino verificado: $actual"
if [[ ${1:-} == --dot-directos ]]; then
  pg psql -X "${connection[@]}" -d "$database" -v ON_ERROR_STOP=1 -f "$script_dir/recordatorios-dot/directos.sql"
  exit 0
fi
if [[ ${1:-} == --dot-compras ]]; then
  pg psql -X "${connection[@]}" -d "$database" -v ON_ERROR_STOP=1 -f "$script_dir/recordatorios-dot/purchases.sql"
  node "$script_dir/legacy_payment_concurrency_test.mjs" "$PG_BIN/psql" "$socket_dir" "$port" "$data_dir" dot-purchases
  exit 0
fi
pg psql -X "${connection[@]}" -d "$database" -v ON_ERROR_STOP=1 -f "$script_dir/recordatorios_aportes_distribuidos_test.sql"
pg psql -X "${connection[@]}" -d "$database" -v ON_ERROR_STOP=1 -f "$script_dir/historical_reconstruction_fixtures.sql"
node "$script_dir/historical_reconstruction_test.mjs" "$PG_BIN/psql" "$socket_dir" "$port" "$data_dir"
if [[ ${RECONSTRUCTION_PREVIEW_ONLY:-0} != 1 ]]; then
  pg psql -X "${connection[@]}" -d "$database" -v ON_ERROR_STOP=1 -f "$script_dir/recordatorios_create_payment_test.sql"
  node "$script_dir/legacy_payment_concurrency_test.mjs" "$PG_BIN/psql" "$socket_dir" "$port" "$data_dir"
  pg psql -X "${connection[@]}" -d "$database" -v ON_ERROR_STOP=1 -f "$script_dir/recordatorios_edit_delete_payment_test.sql"
  node "$script_dir/legacy_payment_concurrency_test.mjs" "$PG_BIN/psql" "$socket_dir" "$port" "$data_dir" corrections
  pg psql -X "${connection[@]}" -d "$database" -v ON_ERROR_STOP=1 -f "$script_dir/recordatorios_destinos_fondos_test.sql"
  node "$script_dir/legacy_payment_concurrency_test.mjs" "$PG_BIN/psql" "$socket_dir" "$port" "$data_dir" destinations
  pg psql -X "${connection[@]}" -d "$database" -v ON_ERROR_STOP=1 -f "$script_dir/recordatorios_recepciones_test.sql"
  node "$script_dir/legacy_payment_concurrency_test.mjs" "$PG_BIN/psql" "$socket_dir" "$port" "$data_dir" receipts
  pg psql -X "${connection[@]}" -d "$database" -v ON_ERROR_STOP=1 -f "$script_dir/recordatorios_distribuciones_test.sql"
  node "$script_dir/legacy_payment_concurrency_test.mjs" "$PG_BIN/psql" "$socket_dir" "$port" "$data_dir" distributions
  pg psql -X "${connection[@]}" -d "$database" -v ON_ERROR_STOP=1 -f "$script_dir/recordatorios_finanzas_test.sql"
  node "$script_dir/legacy_payment_concurrency_test.mjs" "$PG_BIN/psql" "$socket_dir" "$port" "$data_dir" card-reversal
  pg psql -X "${connection[@]}" -d "$database" -v ON_ERROR_STOP=1 -f "$script_dir/recordatorios_transicion_test.sql"
  pg psql -X "${connection[@]}" -d "$database" -v ON_ERROR_STOP=1 -f "$script_dir/recordatorios_oportunidades_test.sql"
fi
echo 'Validación de la migración completada en el clúster descartable.'
