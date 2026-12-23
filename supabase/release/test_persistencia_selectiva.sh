#!/usr/bin/env bash
# Ensayo exclusivamente ficticio de persistencia selectiva; sin respaldo ni restauración.
set -euo pipefail
umask 077
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$script_dir/../.." && pwd)
PG_BIN=${PG_BIN:-$(pg_config --bindir)}
scratch=$(mktemp -d /tmp/recordatorios-db.XXXXXXXX)
data_dir="$scratch/data"
socket="$scratch/socket"
port=55435
mkdir -m 700 "$socket"
pg() {
  local program=$1
  shift
  env -i PATH="$PG_BIN:/usr/bin:/bin" HOME="$scratch" LC_ALL=C LD_LIBRARY_PATH="${PG_LOCAL_LIBRARY_PATH:-}" "$PG_BIN/$program" "$@"
}
cleanup() {
  local result=$?
  if pg pg_ctl -D "$data_dir" status >/dev/null 2>&1; then pg pg_ctl -D "$data_dir" -m fast -w stop >/dev/null || exit 1; fi
  if (( result != 0 )); then tail -15 "$scratch/postgres.log" >&2; fi
  rm -rf -- "$scratch"
  exit "$result"
}
trap cleanup EXIT
init_args=(-D "$data_dir" -U fixture_admin --auth=trust --no-locale -E UTF8)
if [[ -n ${PG_SHARE_DIR:-} ]]; then init_args+=(-L "$PG_SHARE_DIR"); fi
pg initdb "${init_args[@]}" >/dev/null
pg pg_ctl -D "$data_dir" -l "$scratch/postgres.log" -o "-h '' -k '$socket' -p $port -F -c unix_socket_permissions=0700" -w start >/dev/null
conn=(-h "$socket" -p "$port" -U fixture_admin)
database=recordatorios_validation
pg createdb "${conn[@]}" --maintenance-db postgres "$database"
psql_local() { pg psql -X -q -v ON_ERROR_STOP=1 "${conn[@]}" -d "$database" "$@"; }
actual=$(psql_local -At -c "select current_database()||'|'||current_setting('data_directory')||'|'||(inet_server_addr() is null)::text||'|'||(select count(*) from pg_tables where schemaname='public')")
[[ "$actual" == "$database|$data_dir|true|0" ]]
echo 'Destino ficticio verificado, sin escucha TCP.'
psql_local <<'SQL'
create role anon nologin;
create role authenticated nologin;
create schema auth;
create table auth.users(id uuid primary key);
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
grant usage on schema auth,public to anon,authenticated;
grant execute on function auth.uid() to anon,authenticated;
alter default privileges in schema public grant all on tables to anon,authenticated;
create schema fixture;
create function fixture.id(n integer) returns uuid language sql immutable as $$ select ('00000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid $$;
grant usage on schema fixture to authenticated;
insert into auth.users values(fixture.id(1)),(fixture.id(2));
SQL
psql_local -f "$repo/supabase/recordatorios_compras.sql"
psql_local <<'SQL'
insert into public.reminder_savings_accounts(id,owner_id,name) values(fixture.id(11),fixture.id(1),'Cuenta A ficticia'),(fixture.id(12),fixture.id(2),'Cuenta B ficticia');
insert into public.reminder_credit_cards(id,owner_id,name,cut_day,due_day) values(fixture.id(21),fixture.id(1),'Tarjeta A ficticia',10,20),(fixture.id(22),fixture.id(2),'Tarjeta B ficticia',10,20);
SQL
psql_local -f "$repo/supabase/tests/historical_reconstruction_fixtures.sql"
# Caso con único blocker de fondos disponibles y caso apto con cuota parcial.
psql_local <<'SQL'
insert into public.reminder_shared_cases(id,owner_id,title,case_type) values(fixture.id(1005),fixture.id(2),'Fondos sin destinar ficticios','installment'),(fixture.id(1006),fixture.id(1),'Parcial apto ficticio','installment');
insert into public.reminder_case_participants(id,owner_id,case_id,name) values(fixture.id(1107),fixture.id(2),fixture.id(1005),'Responsable pendiente ficticio'),(fixture.id(1108),fixture.id(1),fixture.id(1006),'Responsable apto ficticio');
insert into public.reminder_shared_purchases(id,owner_id,case_id,card_id,description,purchase_date,amount,first_opportunity,second_opportunity,installment_count,first_installment_date) values
 (fixture.id(1241),fixture.id(2),fixture.id(1005),fixture.id(22),'Compra pendiente ficticia','2020-01-01',100,'2020-01-15','2020-02-15',1,'2020-01-15'),
 (fixture.id(1251),fixture.id(1),fixture.id(1006),fixture.id(21),'Compra apta ficticia','2020-01-01',100,'2020-01-15','2020-02-15',2,'2020-01-15');
insert into public.reminder_purchase_shares(owner_id,purchase_id,participant_id,amount) values(fixture.id(2),fixture.id(1241),fixture.id(1107),100),(fixture.id(1),fixture.id(1251),fixture.id(1108),100);
insert into public.reminder_shared_payments(id,owner_id,case_id,participant_id,amount,paid_at,account_id) values(fixture.id(1341),fixture.id(2),fixture.id(1005),fixture.id(1107),20,'2020-01-15',fixture.id(12)),(fixture.id(1351),fixture.id(1),fixture.id(1006),fixture.id(1108),40,'2020-01-15',fixture.id(11));
insert into public.reminder_fund_allocations(id,owner_id,case_id,payment_id,amount,allocated_at,destination_type,card_id) values(fixture.id(1451),fixture.id(1),fixture.id(1006),fixture.id(1351),40,'2020-01-16','card',fixture.id(21));
SQL

bash "$script_dir/preparar_migracion_pausada.sh" --cierre > "$scratch/cierre.sql"
psql_local -f "$scratch/cierre.sql"
bash "$script_dir/preparar_migracion_pausada.sh" --editor > "$scratch/migracion.sql"
psql_local -f "$scratch/migracion.sql"
psql_local -At -f "$script_dir/recordatorios_exportar_fotografia.sql" > "$scratch/blocked.json"
# Verifica que el SQL ejecutable se conserva sincronizado con la consulta de conciliación.
node --input-type=module - "$script_dir" <<'NODE'
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
const dir=process.argv[2];
const read=readFileSync(`${dir}/recordatorios_conciliacion_lectura.sql`,'utf8');
const persist=readFileSync(`${dir}/recordatorios_persistencia_selectiva.sql`,'utf8');
const expected=read.slice(read.indexOf('with\n'),read.indexOf(',\nsummary as (')).replace(/^ union all select null,null,null,null,null,'esquema financiero nuevo presente:[^\n]+\n/m,'\n');
assert.ok(persist.includes(expected));
NODE
# Los permisos de pausa son requisito: con RPC abiertas debe fallar sin escrituras.
psql_local -f "$script_dir/recordatorios_reanudar_rpc.sql"
if psql_local -f "$script_dir/recordatorios_persistencia_selectiva.sql" > "$scratch/unpaused.log" 2>&1; then exit 1; fi
grep -q 'RPC aún permitida' "$scratch/unpaused.log"
psql_local -f "$script_dir/recordatorios_pausar_rpc.sql"
# Fallo después de insertar las aplicaciones de participante, antes de cobertura TC.
psql_local <<'SQL'
create function fixture.fail_card() returns trigger language plpgsql as $$ begin if new.case_id=fixture.id(1006) then raise exception 'fallo ficticio después de aplicar participante'; end if; return new; end $$;
create trigger fixture_fail_card before insert on public.reminder_card_applications for each row execute function fixture.fail_card();
SQL
if psql_local -f "$script_dir/recordatorios_persistencia_selectiva.sql" > "$scratch/failure.log" 2>&1; then exit 1; fi
grep -q 'fallo ficticio después de aplicar participante' "$scratch/failure.log" || { cat "$scratch/failure.log"; exit 1; }
psql_local -At -f "$script_dir/recordatorios_exportar_fotografia.sql" > "$scratch/after-failure.json"
cmp "$scratch/blocked.json" "$scratch/after-failure.json"
psql_local -c 'drop trigger fixture_fail_card on public.reminder_card_applications'
echo 'Fallo intermedio: ninguna aplicación, operación ni fuente cambió.'
psql_local -At -f "$script_dir/recordatorios_persistencia_selectiva.sql" > "$scratch/first.log" 2>&1
sed -n 's/^.*SELECTIVE_RESULT|//p' "$scratch/first.log" > "$scratch/first.txt"
psql_local -At -f "$script_dir/recordatorios_verificar_selectiva.sql" > "$scratch/verified.txt"
cat "$scratch/first.txt"
psql_local -At -f "$script_dir/recordatorios_exportar_fotografia.sql" > "$scratch/after-first.json"
psql_local -At -f "$script_dir/recordatorios_persistencia_selectiva.sql" > "$scratch/second.log" 2>&1
sed -n 's/^.*SELECTIVE_RESULT|//p' "$scratch/second.log" > "$scratch/second.txt"
cat "$scratch/second.txt"
psql_local -At -f "$script_dir/recordatorios_exportar_fotografia.sql" > "$scratch/after-second.json"
cmp "$scratch/after-first.json" "$scratch/after-second.json"
node --input-type=module - "$scratch" <<'NODE'
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
const dir=process.argv[2];
const read=path=>JSON.parse(readFileSync(`${dir}/${path}`,'utf8'));
const result=path=>readFileSync(`${dir}/${path}`,'utf8').trim().split('\n').map(line=>[line.slice(0,line.indexOf('|')),JSON.parse(line.slice(line.indexOf('|')+1))]);
const [first,second]=['first.txt','second.txt'].map(result);
const totals=rows=>rows.find(([type])=>type==='resumen')[1];
assert.equal(totals(first).reconstruidos,2); assert.equal(totals(first).pendientes,4);
assert.equal(totals(first).aplicaciones_nuevas,3); assert.equal(totals(first).coberturas_tc_nuevas,3);
assert.equal(totals(second).ya_reconstruidos,2); assert.equal(totals(second).reconstruidos,0);
assert.equal(totals(second).aplicaciones_nuevas,0); assert.equal(totals(second).coberturas_tc_nuevas,0);
assert.equal(totals(second).pendientes,4);
const verified=totals(result('verified.txt'));
assert.equal(verified.reconstruidos_verificados,2); assert.equal(verified.pendientes,4);
assert.equal(verified.aptos_sin_reconstruir,0); assert.equal(verified.previos_incompatibles,0);
assert.equal(verified.aplicaciones_historicas,3); assert.equal(verified.coberturas_tc_historicas,3); assert.equal(verified.recepciones,0);
assert.equal(verified.fuentes_originales_intactas,true); assert.equal(verified.diferencias_casos_reconstruidos_centavos,0);
const {data:before}=read('blocked.json'); const {data:after}=read('after-first.json');
for(const key of Object.keys(before).filter(k=>k!=='newFinancialCounts')) assert.deepEqual(after[key],before[key]);
assert.deepEqual(after.newFinancialCounts,{receipts:0,operations:2,applications:3,cardApplications:3,legacyOperations:0});
assert.ok(first.some(([type,row])=>type==='caso'&&row.case_id.endsWith('1003')&&row.estado==='reconstruido'));
assert.ok(first.some(([type,row])=>type==='caso'&&row.case_id.endsWith('1006')&&row.estado==='reconstruido'));
assert.ok(first.some(([type,row])=>type==='caso'&&row.case_id.endsWith('1005')&&row.estado==='pendiente'&&row.motivos.length===1&&row.motivos[0].includes('fondos históricos sin destinar')));
console.log('Selección y reejecución: 2 reconstruidos, 4 pendientes, 0 duplicados y fuentes originales intactas.');
NODE
# Comprobar físicamente que pendientes no recibieron filas.
[[ $(psql_local -At -c "select count(*) from public.reminder_obligation_applications where case_id not in (fixture.id(1003),fixture.id(1006))") == 0 ]]
[[ $(psql_local -At -c "select count(*) from public.reminder_card_applications where case_id not in (fixture.id(1003),fixture.id(1006))") == 0 ]]
for owner in 1 2; do
 psql_local -At -c "set role authenticated; set request.jwt.claim.sub='00000000-0000-4000-8000-00000000000$owner'; select public.reminder_financial_snapshot(fixture.id($owner))" > "$scratch/financial-$owner.json"
done
node "$repo/supabase/tests/recordatorios_legacy_coexistence_test.mjs" "$scratch/blocked.json" "$scratch/financial-1.json" "$scratch/financial-2.json" selective
psql_local -f "$script_dir/recordatorios_reanudar_rpc.sql"
# Formulario tradicional de tres casos pendientes y protección del modo distribuido.
psql_local <<'SQL'
begin;
set local role authenticated;
set local request.jwt.claim.sub='00000000-0000-4000-8000-000000000001';
do $$
declare proposal jsonb; result jsonb;
begin
 proposal:=public.reminder_preview_receipt(fixture.id(1),fixture.id(11),'Ficticio',1,'2020-03-22','',jsonb_build_array(jsonb_build_object('case_id',fixture.id(1001),'purchase_id',fixture.id(1201),'participant_id',fixture.id(1101),'amount',1)));
 if proposal->>'status'<>'reconciliation_required' then raise exception 'Se permitió distribuir historia pendiente'; end if;
 proposal:=public.reminder_preview_receipt(fixture.id(1),fixture.id(11),'Ficticio',30,'2020-03-22','',jsonb_build_array(jsonb_build_object('case_id',fixture.id(1006),'purchase_id',fixture.id(1251),'participant_id',fixture.id(1108),'amount',30)));
 if proposal->>'status'<>'ready' or jsonb_array_length(proposal->'applications')<>2 or (proposal->'applications'->0->>'amount_cents')::int<>1000 or (proposal->'applications'->1->>'amount_cents')::int<>2000 then raise exception 'Caso apto no permite seguir desde la cuota parcial: %',proposal; end if;
 result:=public.reminder_create_payment(fixture.id(1),fixture.id(9991),fixture.id(1001),fixture.id(1101),1,'2020-03-22','Transferencia','account',fixture.id(11),null,'Ficticio');
 if result->>'payment_id' is null then raise exception 'Falló el aporte tradicional'; end if;
end $$;
set local request.jwt.claim.sub='00000000-0000-4000-8000-000000000002';
do $$
declare result jsonb;
begin
 result:=public.reminder_create_payment(fixture.id(2),fixture.id(9992),fixture.id(1002),fixture.id(1102),1,'2020-03-22','Transferencia','account',fixture.id(12),null,'Ficticio');
 if result->>'payment_id' is null then raise exception 'Falló el aporte tradicional excedente'; end if;
 result:=public.reminder_create_payment(fixture.id(2),fixture.id(9993),fixture.id(1004),fixture.id(1106),1,'2020-03-22','Transferencia','account',fixture.id(12),null,'Ficticio');
 if result->>'payment_id' is null then raise exception 'Falló el aporte tradicional compartido'; end if;
 result:=public.reminder_create_allocation(fixture.id(2),fixture.id(9994),fixture.id(1005),fixture.id(1341),10,'2020-03-22','card',fixture.id(22),null,'Ficticio');
 if result->>'allocation_id' is null then raise exception 'Los fondos históricos pendientes dejaron de estar disponibles'; end if;
end $$;
rollback;
SQL
psql_local -At -f "$script_dir/recordatorios_exportar_fotografia.sql" > "$scratch/after-legacy-test.json"
cmp "$scratch/after-second.json" "$scratch/after-legacy-test.json"
echo 'Casos pendientes admiten el formulario tradicional; apto permite avanzar desde cuota parcial. Las pruebas se revirtieron.'
