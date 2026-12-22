\set ON_ERROR_STOP on
-- Ejecutar exclusivamente sobre una copia aislada ya autorizada o en el ensayo ficticio.
begin isolation level repeatable read read only;
\ir recordatorios_snapshot_source.sql
\echo :snapshot
commit;
