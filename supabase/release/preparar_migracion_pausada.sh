#!/usr/bin/env bash
# Emite SQL para revisión; no abre conexiones ni ejecuta migraciones.
set -euo pipefail
release=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
supabase=$(dirname "$release")
printf '\\set ON_ERROR_STOP on\nbegin;\n'
for migration in recordatorios_compras recordatorios_aportes_distribuidos recordatorios_crear_aporte recordatorios_editar_eliminar_aporte recordatorios_destinos_fondos recordatorios_recepciones recordatorios_distribuciones recordatorios_abonos_reversiones recordatorios_lecturas_financieras recordatorios_transicion; do
  printf '\n-- %s.sql\n' "$migration"
  sed -E '/^(begin|commit);[[:space:]]*$/d' "$supabase/$migration.sql"
done
sed -E '/^(begin|commit);[[:space:]]*$/d' "$release/recordatorios_pausar_rpc.sql"
cat "$release/recordatorios_verificar_pausa.sql"
printf '\ncommit;\n'
