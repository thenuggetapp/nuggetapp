-- =====================================================================
-- Remove everything the bulk import migration created, e.g. after
-- testing on DEV (Category B: "remove the newly created objects").
--
-- Touches ONLY bulk-import objects. It does not change public.restaurants
-- or any other existing table. Restaurants you published during testing
-- stay in public.restaurants; delete those separately if needed.
-- Run with: psql "$DEVURL" -f scripts/bulk-import/dev_cleanup.sql
-- =====================================================================
begin;

drop trigger  if exists import_file_uploaded on storage.objects;
drop function if exists public.on_import_file_uploaded();
drop function if exists public.start_pending_imports();
do $$ begin
  if exists (select 1 from pg_namespace where nspname = 'cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'start-pending-imports';
  end if;
end $$;

drop view if exists public.import_review_queue;
drop view if exists public.import_batch_summary;

drop function if exists public.publish_import_row(uuid, text, uuid);
drop function if exists public.verify_import_field(uuid, text, jsonb, text);
drop function if exists public.import_hours_to_opening_times(jsonb);
drop function if exists public.import_make_slug(text, text);
drop function if exists public.rollback_import_batch(uuid);
drop function if exists public.claim_import_rows(uuid, int);

drop table if exists public.restaurant_imports;
drop table if exists public.import_batches;
drop function if exists public.import_touch_updated_at();

-- The 'imports' bucket can't be deleted with SQL (Supabase blocks direct
-- deletes on storage tables). After this script, delete it with the Storage API:
--   curl -X DELETE "https://<ref>.supabase.co/storage/v1/bucket/imports" \
--     -H "apikey: $SERVICE_KEY" -H "Authorization: Bearer $SERVICE_KEY"
-- (Empty the bucket first in Studio if any test files were uploaded.)

do $$ begin
  delete from vault.secrets where name in ('import_function_url', 'import_webhook_secret', 'import_function_jwt');
exception when insufficient_privilege then
  raise notice 'Skipped Vault clean-up (no permission); remove import_* secrets in the dashboard if they were set';
end $$;

commit;
