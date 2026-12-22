\set ON_ERROR_STOP on
-- Exclusivamente para el guion local; no es una migración ni una RPC.
do $$
begin
  if current_database() <> 'recordatorios_validation' or current_user <> 'fixture_admin'
    or inet_server_addr() is not null or current_setting('listen_addresses') <> ''
    or current_setting('data_directory') not like '/tmp/recordatorios-db.%/data' then
    raise exception 'Persistencia de reconstrucción fuera del clúster descartable.';
  end if;
end $$;

begin;
create temp table reconstruction_plan on commit drop as select :'plan'::jsonb as data;
do $$
declare
  operation jsonb;
  operation_owner uuid;
  operation_key uuid;
  inserted_key uuid;
  saved_hash text;
begin
  for operation in select jsonb_array_elements(data) from reconstruction_plan loop
    operation_owner := (operation->>'ownerId')::uuid;
    operation_key := (operation->>'operationId')::uuid;
    insert into public.reminder_financial_operations (owner_id, id, operation_type, request_hash, result, notes)
    values (operation_owner, operation_key, 'historical_reconstruction', operation->>'hash', operation->'audit', 'Reconstrucción ficticia en PostgreSQL local')
    on conflict (owner_id, id) do nothing returning id into inserted_key;
    if not found then
      select request_hash into saved_hash from public.reminder_financial_operations where owner_id = operation_owner and id = operation_key;
      if saved_hash is distinct from operation->>'hash' then
        raise exception 'Conflicto de clave de reconstrucción';
      end if;
      continue;
    end if;

    insert into public.reminder_obligation_applications
      (owner_id, case_id, payment_id, purchase_id, participant_id, installment_number, amount, operation_id, origin)
    select operation_owner, "caseId", "paymentId", "purchaseId", "participantId", "installmentNumber", "amountCents" / 100.0, operation_key, origin
    from jsonb_to_recordset(operation->'applications') as row("caseId" uuid, "paymentId" uuid, "purchaseId" uuid,
      "participantId" uuid, "installmentNumber" integer, "amountCents" bigint, origin text);
    insert into public.reminder_card_applications
      (owner_id, case_id, fund_allocation_id, payment_id, purchase_id, participant_id, installment_number, card_id, amount, operation_id, origin, source_type)
    select operation_owner, "caseId", "fundAllocationId", "paymentId", "purchaseId", "participantId", "installmentNumber", "cardId", "amountCents" / 100.0, operation_key, origin, "sourceType"
    from jsonb_to_recordset(operation->'cardApplications') as row("caseId" uuid, "fundAllocationId" uuid, "paymentId" uuid,
      "purchaseId" uuid, "participantId" uuid, "installmentNumber" integer, "cardId" uuid, "amountCents" bigint, origin text, "sourceType" text);
  end loop;
end $$;
commit;
