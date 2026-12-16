-- Fallback if Supabase won't let you put a trigger on storage.objects.
-- Every 5 minutes, look for CSV files in the 'imports' bucket that have
-- not been imported yet and start them. Needs pg_cron (Dashboard ->
-- Database -> Extensions -> pg_cron) and the same two Vault secrets.

create extension if not exists pg_cron;

create or replace function public.start_pending_imports()
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  f record;
  n int := 0;
  fn_url text;
  secret text;
  jwt text;
begin
  select decrypted_secret into fn_url from vault.decrypted_secrets where name = 'import_function_url';
  select decrypted_secret into secret from vault.decrypted_secrets where name = 'import_webhook_secret';
  -- Optional: the branch's anon key, only needed while the function has
  -- JWT verification on (no verify_jwt = false in supabase/config.toml).
  select decrypted_secret into jwt from vault.decrypted_secrets where name = 'import_function_jwt';
  if fn_url is null or secret is null then
    raise warning 'Bulk import: Vault secrets are not set';
    return 0;
  end if;

  for f in
    select o.bucket_id, o.name
      from storage.objects o
     where o.bucket_id = 'imports'
       and lower(o.name) like '%.csv'
       and not exists (select 1 from public.import_batches b
                        where b.file_bucket = o.bucket_id and b.file_path = o.name)
  loop
    perform net.http_post(
      url     := fn_url,
      headers := jsonb_build_object('Content-Type','application/json','x-import-secret', secret)
                 || case when jwt is not null
                         then jsonb_build_object('Authorization', 'Bearer ' || jwt)
                         else '{}'::jsonb end,
      body    := jsonb_build_object('bucket', f.bucket_id, 'path', f.name)
    );
    n := n + 1;
  end loop;
  return n;
end $$;

select cron.schedule('start-pending-imports', '*/5 * * * *', $$select public.start_pending_imports()$$);
