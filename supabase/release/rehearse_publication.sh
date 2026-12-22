#!/usr/bin/env bash
# Ensayo exclusivamente ficticio del respaldo, congelamiento y conciliación.
set -euo pipefail
umask 077
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$script_dir/../.." && pwd)
PG_BIN=${PG_BIN:-$(pg_config --bindir)}
scratch=$(mktemp -d /tmp/recordatorios-db.XXXXXXXX)
data_dir="$scratch/data"
socket="$scratch/socket"
port=55434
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
# Consulta del SQL Editor sobre el esquema legado, antes de migrar.
psql_local -At -c "begin read only" -f "$script_dir/recordatorios_conciliacion_lectura.sql" -c "rollback" > "$scratch/readonly.txt"
# Solo en este ensayo se inspeccionan todas las filas ficticias para comparar con TypeScript.
python3 - "$script_dir/recordatorios_conciliacion_lectura.sql" "$scratch/readonly-all.sql" "$scratch/readonly-difference.sql" <<'PYTEST'
import pathlib, sys
sql=pathlib.Path(sys.argv[1]).read_text()
marker="select 'resumen' tipo, result detalle from summary"
assert sql.count(marker)==1
pathlib.Path(sys.argv[2]).write_text(sql.split(marker)[0]+"select coalesce(jsonb_agg(to_jsonb(q)), '[]') from classified q;\n")
# Alterar solo la expresión de prueba: ningún dato cambia.
assert sql.count("0) received_proposed,")==1
pathlib.Path(sys.argv[3]).write_text(sql.replace("0) received_proposed,", "0) + case when q.purchase_id=\'00000000-0000-4000-8000-000000001221\' and q.installment_number=1 then 1 else 0 end received_proposed,"))
PYTEST
psql_local -At -f "$scratch/readonly-all.sql" > "$scratch/readonly-all.json"
cat "$scratch/readonly.txt"
psql_local -At -c "begin read only" -f "$scratch/readonly-difference.sql" -c "rollback" > "$scratch/readonly-difference.txt"
python3 - "$scratch/readonly-difference.txt" <<'PYTEST'
import json, pathlib, sys
rows=[(kind,json.loads(value)) for kind,value in (line.split("|",1) for line in pathlib.Path(sys.argv[1]).read_text().splitlines())]
summary=next(row for kind,row in rows if kind=="resumen")
assert summary["different"]==2
assert all(row["delta_received_cents"]==1 for kind,row in rows if kind=="diferencia_cuota")
print("Discrepancia provocada de un centavo detectada por cuota, sin modificar datos.")
PYTEST
# La ventana definitiva cierra primero el esquema legado y toma el respaldo.
psql_local -f "$script_dir/recordatorios_cerrar_escrituras.sql"
psql_local -f "$script_dir/recordatorios_verificar_pausa.sql"
pg pg_dump "${conn[@]}" -d "$database" --format=custom --no-owner -f "$scratch/respaldo-legado.dump"
pg pg_restore --list "$scratch/respaldo-legado.dump" > "$scratch/respaldo-legado-lista.txt"
echo 'Cierre legado verificado antes del respaldo definitivo.'
bash "$script_dir/preparar_migracion_pausada.sh" > "$scratch/migracion-pausada.sql"
psql_local -f "$scratch/migracion-pausada.sql"
psql_local -f "$script_dir/recordatorios_verificar_pausa.sql"
echo 'Escritura directa y RPC mutantes pausadas.'
psql_local -At -f "$script_dir/recordatorios_exportar_fotografia.sql" > "$scratch/blocked.json"
printf '{}\n' > "$scratch/no-evidence.json"
preview() { node "$script_dir/preview_historical_reconstruction.mjs" "$@"; }
rc=0
preview "$scratch/blocked.json" "$scratch/no-evidence.json" "$scratch/blocked-report.json" "$scratch/blocked-plan.sql" || rc=$?
[[ "$rc" == 2 && ! -e "$scratch/blocked-plan.sql" ]]
node --input-type=module - "$scratch/readonly-all.json" "$scratch/blocked-report.json" "$scratch/readonly.txt" <<'NODETEST'
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
const [sqlPath, reportPath, summaryPath] = process.argv.slice(2);
const rows=JSON.parse(readFileSync(sqlPath,'utf8'));
const report=JSON.parse(readFileSync(reportPath,'utf8'));
const key=(caseId,purchaseId,participantId,number)=>[caseId,purchaseId,participantId,number].join('/');
const actual=new Map(rows.map(r=>[key(r.case_id,r.purchase_id,r.participant_id,r.installment_number),r]));
let count=0;
for(const c of report.cases) for(const before of c.reference){
 const k=key(before.caseId,before.purchaseId,before.participantId,before.installmentNumber);
 const row=actual.get(k);
 const after=c.proposed.find(a=>key(a.caseId,a.purchaseId,a.participantId,a.installmentNumber)===k);
 assert.ok(row&&after,k);
 for(const [field,value] of Object.entries({due_date:before.dueDate,assigned_cents:before.assignedCents,nominal_cents:before.nominalCents,received_before:before.receivedCents,received_proposed:after.receivedCents,card_before:before.cardPaidCents,card_proposed:after.cardPaidCents,displayed_card_before:before.displayCardPaidCents,displayed_card_proposed:after.displayCardPaidCents})) assert.equal(row[field],value,`${k} ${field}`);
 count++;
}
assert.equal(count,rows.length);
const summary=JSON.parse(readFileSync(summaryPath,'utf8').split('\n').find(l=>l.startsWith('resumen|')).slice(8));
assert.equal(summary.cases_pending,3);
assert.equal(summary.obligations,count);
assert.equal(summary.different,0);
assert.equal(summary.matching_verified+summary.pending_review,count);
console.log(`SQL de solo lectura coincide con TypeScript en ${count} obligaciones; ${summary.cases_pending} casos pendientes.`);
NODETEST

psql_local -At -f "$script_dir/recordatorios_exportar_fotografia.sql" > "$scratch/unchanged.json"
cmp "$scratch/blocked.json" "$scratch/unchanged.json"
echo 'Previa bloqueó empates y excedentes sin modificar la fuente.'
# Las lecturas nuevas deben preservar una fuente que aún no se reconstruyó.
for owner in 1 2; do
  psql_local -At -c "set role authenticated; set request.jwt.claim.sub='00000000-0000-4000-8000-00000000000$owner'; select public.reminder_financial_snapshot(fixture.id($owner))" > "$scratch/financial-$owner.json"
done
node "$repo/supabase/tests/recordatorios_legacy_coexistence_test.mjs" "$scratch/blocked.json" "$scratch/financial-1.json" "$scratch/financial-2.json"
psql_local -f "$script_dir/recordatorios_reanudar_rpc.sql"
psql_local <<'SQL'
begin;
set local role authenticated;
set local request.jwt.claim.sub='00000000-0000-4000-8000-000000000001';
do $$
declare proposal jsonb; result jsonb;
begin
 proposal:=public.reminder_preview_receipt(fixture.id(1),fixture.id(11),'Ficticio',1,'2020-03-22','',jsonb_build_array(jsonb_build_object('case_id',fixture.id(1001),'purchase_id',fixture.id(1201),'participant_id',fixture.id(1101),'amount',1)));
 if proposal->>'status'<>'reconciliation_required' then raise exception 'Se permitió distribuir historia sin conciliar'; end if;
 result:=public.reminder_create_payment(fixture.id(1),fixture.id(9991),fixture.id(1001),fixture.id(1101),1,'2020-03-22','Transferencia','account',fixture.id(11),null,'Ficticio');
 if result->>'payment_id' is null then raise exception 'Falló el aporte tradicional'; end if;
 raise notice 'La distribución de historia pendiente se bloquea y el aporte tradicional sigue disponible.';
end $$;
rollback;
SQL
psql_local -f "$script_dir/recordatorios_pausar_rpc.sql"
psql_local -f "$script_dir/recordatorios_verificar_pausa.sql"
psql_local -At -f "$script_dir/recordatorios_exportar_fotografia.sql" > "$scratch/after-coexistence.json"
cmp "$scratch/blocked.json" "$scratch/after-coexistence.json"

# Simular exclusivamente una resolución revisada de los datos de prueba.
psql_local <<'SQL'
update public.reminder_shared_payments set amount=60 where id=fixture.id(1311);
update public.reminder_fund_allocations set amount=60 where id=fixture.id(1411);
update public.reminder_shared_payments set amount=50 where id=fixture.id(1331);
SQL
psql_local -At -c "select jsonb_object_agg(c.id,jsonb_build_object('purchaseIds',(select jsonb_agg(p.id order by o.position) from public.reminder_shared_purchases p join fixture.historical_purchase_order o on o.purchase_id=p.id where p.case_id=c.id),'evidence','Orden observado en fixture ficticia; revisión de atribución compartida de prueba','sharedCardInferenceAccepted',true)) from public.reminder_shared_cases c" > "$scratch/evidence.json"
psql_local -At -f "$script_dir/recordatorios_exportar_fotografia.sql" > "$scratch/source.json"
preview "$scratch/source.json" "$scratch/evidence.json" "$scratch/report.json" "$scratch/plan.sql"
test -s "$scratch/plan.sql"
pg pg_dump "${conn[@]}" -d "$database" --format=custom --no-owner -f "$scratch/respaldo.dump"
pg pg_restore --list "$scratch/respaldo.dump" > "$scratch/respaldo-lista.txt"
sha256sum "$scratch/respaldo.dump" | cut -d ' ' -f 1 > "$scratch/respaldo.sha256"
pg createdb "${conn[@]}" --maintenance-db postgres recordatorios_restore
pg pg_restore "${conn[@]}" -d recordatorios_restore --no-owner --exit-on-error "$scratch/respaldo.dump"
database=recordatorios_restore
psql_local -At -f "$script_dir/recordatorios_exportar_fotografia.sql" > "$scratch/restored.json"
cmp "$scratch/source.json" "$scratch/restored.json"
echo 'Respaldo restaurado en segunda base ficticia; huella exacta coincide.'
psql_local -f "$script_dir/recordatorios_verificar_pausa.sql"
# Una modificación posterior invalida el plan, aun si no cambia los importes.
psql_local -c "update public.reminder_shared_cases set title=title||' cambiado' where id=fixture.id(1001)"
if psql_local -v plan_file="$scratch/plan.sql" -f "$script_dir/recordatorios_aplicar_plan.sql" > "$scratch/stale.log" 2>&1; then
  echo 'ERROR: aceptó el plan desactualizado'; exit 1
fi
grep -q 'fotografía modificada' "$scratch/stale.log"
echo 'Plan desactualizado rechazado.'
[[ "$(psql_local -At -c 'select count(*) from public.reminder_obligation_applications')" == 0 ]]
psql_local -c "update public.reminder_shared_cases set title='Reconstrucción parcial y empate' where id=fixture.id(1001)"
psql_local -At -f "$script_dir/recordatorios_exportar_fotografia.sql" > "$scratch/restored-again.json"
cmp "$scratch/source.json" "$scratch/restored-again.json"
psql_local -v plan_file="$scratch/plan.sql" -f "$script_dir/recordatorios_aplicar_plan.sql"
psql_local -At -f "$script_dir/recordatorios_exportar_fotografia.sql" > "$scratch/applied.json"
psql_local -At -f "$script_dir/recordatorios_exportar_verificacion.sql" > "$scratch/verification.json"
node "$script_dir/verify_historical_reconstruction.mjs" "$scratch/source.json" "$scratch/report.json" "$scratch/verification.json"
node --input-type=module - "$scratch/source.json" "$scratch/applied.json" "$scratch/report.json" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const [before,after,report]=process.argv.slice(2).map(p=>JSON.parse(readFileSync(p,"utf8")));
const newCounts=after.data.newFinancialCounts;
delete before.data.newFinancialCounts; delete after.data.newFinancialCounts;
assert.deepEqual(before.data,after.data);
assert.equal(newCounts.applications,report.plannedRows.applications);
assert.equal(newCounts.cardApplications,report.plannedRows.cardApplications);
assert.equal(newCounts.operations,report.plannedRows.operations);
assert.equal(newCounts.receipts,0);
console.log("Reconstrucción persistida: fuentes intactas, conteos correctos y cero nuevas recepciones.",JSON.stringify(newCounts));
JS
if psql_local -v plan_file="$scratch/plan.sql" -f "$script_dir/recordatorios_aplicar_plan.sql" > "$scratch/repeat.log" 2>&1; then
  echo 'ERROR: reaplicó el plan'; exit 1
fi
psql_local -At -f "$script_dir/recordatorios_exportar_fotografia.sql" > "$scratch/repeated.json"
cmp "$scratch/applied.json" "$scratch/repeated.json"
echo 'Reejecución rechazada sin filas duplicadas.'
psql_local -f "$script_dir/recordatorios_reanudar_rpc.sql"
psql_local -At -c "select has_function_privilege('authenticated','public.reminder_confirm_receipt(uuid,uuid,uuid,text,numeric,date,text,jsonb,jsonb)','EXECUTE') and not has_any_column_privilege('authenticated','public.reminder_shared_payments','INSERT') and not has_table_privilege('authenticated','public.reminder_shared_payments','DELETE')" | grep -qx t
psql_local <<'SQL'
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
do $$ begin
 begin
  insert into public.reminder_shared_payments(owner_id,case_id,participant_id,amount,paid_at)
    values(fixture.id(1),fixture.id(1001),fixture.id(1101),1,'2020-03-20');
  raise exception 'La escritura anterior debía fallar.';
 exception when insufficient_privilege then
  raise notice 'Escritura anterior rechazada: 42501.';
 end;
end $$;
reset role;
SQL
echo 'Reanudación mantiene rechazo de escrituras directas y habilita RPC.'
# Confirmación ficticia después de activar. La pausa posterior debe conservarla.
psql_local <<'SQL'
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
select public.reminder_confirm_receipt(fixture.id(1),fixture.id(1951),fixture.id(11),'Depositante ficticio',5,'2020-03-20','Prueba posterior a activación',
 jsonb_build_array(jsonb_build_object('case_id',fixture.id(1001),'purchase_id',fixture.id(1201),'participant_id',fixture.id(1101),'amount',5)),
 public.reminder_preview_receipt(fixture.id(1),fixture.id(11),'Depositante ficticio',5,'2020-03-20','Prueba posterior a activación',
 jsonb_build_array(jsonb_build_object('case_id',fixture.id(1001),'purchase_id',fixture.id(1201),'participant_id',fixture.id(1101),'amount',5))));
reset role;
do $$ begin
 if not exists(select 1 from public.reminder_payment_receipts where operation_id=fixture.id(1951) and amount=5) then raise exception 'Falta movimiento confirmado'; end if;
end $$;
SQL
psql_local -At -f "$script_dir/recordatorios_exportar_fotografia.sql" > "$scratch/activated.json"
psql_local -f "$script_dir/recordatorios_pausar_rpc.sql"
psql_local -f "$script_dir/recordatorios_verificar_pausa.sql"
psql_local -At -f "$script_dir/recordatorios_exportar_fotografia.sql" > "$scratch/paused-again.json"
psql_local <<'SQL'
set role authenticated;
select set_config('request.jwt.claim.sub',fixture.id(1)::text,false);
do $$ begin
 begin
  perform public.reminder_confirm_receipt(fixture.id(1),fixture.id(1952),fixture.id(11),'Depositante ficticio',1,'2020-03-20','Prueba pausa','[]','{}');
  raise exception 'La RPC pausada debía fallar.';
 exception when insufficient_privilege then
  raise notice 'RPC durante pausa rechazada: 42501.';
 end;
end $$;
reset role;
SQL
psql_local -At -f "$script_dir/recordatorios_exportar_fotografia.sql" > "$scratch/paused-again.json"
cmp "$scratch/activated.json" "$scratch/paused-again.json"
echo 'Pausa posterior a activación conserva el depósito confirmado; ensayo completado.'
