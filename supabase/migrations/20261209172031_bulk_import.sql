-- =====================================================================
-- Nugget bulk import: CSV in Supabase Storage -> auto-filled restaurant
-- records waiting in a review queue.
--
-- HOW TO USE (Faith's process): run `supabase migration new bulk_import`
-- and paste this whole file into the new file it creates in
-- supabase/migrations/. Never run it by hand on main / production.
--
-- Nothing here touches your live restaurants table. Imported rows land
-- in public.restaurant_imports with status 'needs_review'. A person
-- checks the flagged fields, then publishes with publish_import_row() (part 2 below).
-- =====================================================================

create extension if not exists pg_net with schema extensions;

-- ---------------------------------------------------------------------
-- 1. Storage bucket where people drop CSV files
-- ---------------------------------------------------------------------
insert into storage.buckets (id, name, public)
values ('imports', 'imports', false)
on conflict (id) do nothing;

-- ---------------------------------------------------------------------
-- 2. One row per uploaded file (lets us track and undo a whole import)
-- ---------------------------------------------------------------------
create table if not exists public.import_batches (
  id            uuid primary key default gen_random_uuid(),
  file_bucket   text not null,
  file_path     text not null,
  status        text not null default 'parsing'
                check (status in ('parsing','processing','done','failed','rolled_back')),
  total_rows    int  not null default 0,
  error         text,
  created_at    timestamptz not null default now(),
  finished_at   timestamptz,
  unique (file_bucket, file_path)
);

-- ---------------------------------------------------------------------
-- 3. Staging table: one row per restaurant in the file.
--    Columns mirror the four tabs of the "Restaurant Information" form.
-- ---------------------------------------------------------------------
create table if not exists public.restaurant_imports (
  id               uuid primary key default gen_random_uuid(),
  batch_id         uuid not null references public.import_batches(id) on delete cascade,
  row_number       int  not null,
  raw              jsonb not null,                -- the original CSV row, untouched

  status           text not null default 'imported'
                   check (status in ('imported','processing','needs_review',
                                     'verified','published','rejected','error')),
  reject_reason    text,
  error            text,
  duplicate_of     text,                          -- id of the record this duplicates

  -- Basic Info tab
  name             text,
  cuisine          text,
  description      text,
  phone            text,
  price_level      smallint check (price_level between 1 and 4),
  website_url      text,
  google_maps_url  text,
  booking_url      text,
  image_url        text,

  -- Location tab
  address          text,
  city             text,
  state            text,                          -- 'NC', 'ON', 'NSW' (lib/regions.ts)
  country          text,
  latitude         double precision,
  longitude        double precision,
  google_place_id  text,
  business_status  text,

  -- Opening Hours tab: {"monday":[{"open":"11:00","close":"22:00"}], "tuesday":[], ...}
  -- An empty list means closed that day.
  opening_hours    jsonb,

  -- Amenities tab: {"kids_menu": true, "high_chairs": true, ...}
  amenities        jsonb not null default '{}'::jsonb,

  -- Per-field flag: {"kids_menu": {"status":"needs_check","source":"ai","note":"..."}}
  -- status is one of: verified | needs_check | missing
  field_flags      jsonb not null default '{}'::jsonb,

  recommended_by   text,                          -- powers the "Recommended by" badge
  source           text,                          -- e.g. 'Charlotte Local Hero list'

  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);

create index if not exists restaurant_imports_batch_status_idx
  on public.restaurant_imports (batch_id, status);
create index if not exists restaurant_imports_city_status_idx
  on public.restaurant_imports (city, status);
create index if not exists restaurant_imports_name_idx
  on public.restaurant_imports (lower(name));

-- Dedupe safety net: the same Google place can only be live in staging once.
create unique index if not exists restaurant_imports_place_unique
  on public.restaurant_imports (google_place_id)
  where google_place_id is not null and status not in ('rejected','error');

-- Keep updated_at fresh
create or replace function public.import_touch_updated_at() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

drop trigger if exists restaurant_imports_touch on public.restaurant_imports;
create trigger restaurant_imports_touch
  before update on public.restaurant_imports
  for each row execute function public.import_touch_updated_at();

-- ---------------------------------------------------------------------
-- 4. Lock rows for processing so two workers never handle the same row
-- ---------------------------------------------------------------------
create or replace function public.claim_import_rows(p_batch uuid, p_limit int)
returns setof public.restaurant_imports
language sql
security definer
set search_path = public
as $$
  update public.restaurant_imports r
     set status = 'processing'
   where r.id in (
     select id from public.restaurant_imports
      where batch_id = p_batch and status = 'imported'
      order by row_number
      limit p_limit
      for update skip locked
   )
  returning r.*;
$$;

-- ---------------------------------------------------------------------
-- 5. Undo a bad import: removes every row from that file that is not
--    already published. Returns how many rows were removed.
-- ---------------------------------------------------------------------
create or replace function public.rollback_import_batch(p_batch uuid)
returns int
language plpgsql
security definer
set search_path = public
as $$
declare
  n int;
begin
  delete from public.restaurant_imports
   where batch_id = p_batch
     and status <> 'published';
  get diagnostics n = row_count;

  update public.import_batches
     set status = 'rolled_back', finished_at = now()
   where id = p_batch;

  return n;
end $$;

-- ---------------------------------------------------------------------
-- 6. Review queue: what a person needs to look at, easiest first
-- ---------------------------------------------------------------------
create or replace view public.import_review_queue
with (security_invoker = true) as
select
  r.id,
  r.batch_id,
  r.name,
  r.city,
  r.address,
  r.recommended_by,
  (select count(*) from jsonb_each(r.field_flags) f
    where f.value->>'status' = 'missing')                     as missing_count,
  (select count(*) from jsonb_each(r.field_flags) f
    where f.value->>'status' = 'needs_check')                 as needs_check_count,
  (select coalesce(array_agg(f.key order by f.key), '{}') from jsonb_each(r.field_flags) f
    where f.value->>'status' = 'missing')                     as missing_fields,
  (select coalesce(array_agg(f.key order by f.key), '{}') from jsonb_each(r.field_flags) f
    where f.value->>'status' = 'needs_check')                 as needs_check_fields,
  r.created_at
from public.restaurant_imports r
where r.status = 'needs_review'
order by r.city, missing_count, needs_check_count;

-- Progress per uploaded file
create or replace view public.import_batch_summary
with (security_invoker = true) as
select
  b.id, b.file_path, b.status, b.total_rows, b.created_at, b.finished_at,
  count(*) filter (where r.status = 'needs_review') as needs_review,
  count(*) filter (where r.status = 'rejected')     as rejected,
  count(*) filter (where r.status = 'error')        as errors,
  count(*) filter (where r.status in ('imported','processing')) as still_working,
  count(*) filter (where r.status = 'published')    as published
from public.import_batches b
left join public.restaurant_imports r on r.batch_id = b.id
group by b.id;

-- ---------------------------------------------------------------------
-- 7. Security: only the service role (the import function) can write.
--    Add a SELECT/UPDATE policy for your admin role so the dashboard
--    can show and edit the review queue, e.g.:
--
--    create policy "admins manage imports" on public.restaurant_imports
--      for all to authenticated
--      using ( (auth.jwt() -> 'app_metadata' ->> 'role') = 'admin' )
--      with check ( (auth.jwt() -> 'app_metadata' ->> 'role') = 'admin' );
-- ---------------------------------------------------------------------
alter table public.import_batches     enable row level security;
alter table public.restaurant_imports enable row level security;

revoke all on function public.claim_import_rows(uuid, int)   from public, anon, authenticated;
revoke all on function public.rollback_import_batch(uuid)    from public, anon;

-- ---------------------------------------------------------------------
-- 8. Automatic start: when a .csv lands in the 'imports' bucket,
--    call the import function.
--
--    Before this works, store two secrets in Vault (Dashboard ->
--    Project Settings -> Vault, or run once in the SQL editor):
--
--      select vault.create_secret('https://<project-ref>.supabase.co/functions/v1/import-restaurants', 'import_function_url');
--      select vault.create_secret('<same value as IMPORT_WEBHOOK_SECRET>', 'import_webhook_secret');
-- ---------------------------------------------------------------------
create or replace function public.on_import_file_uploaded()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  fn_url text;
  secret text;
  jwt text;
begin
  if new.bucket_id <> 'imports' or lower(new.name) not like '%.csv' then
    return new;
  end if;

  select decrypted_secret into fn_url from vault.decrypted_secrets where name = 'import_function_url';
  select decrypted_secret into secret from vault.decrypted_secrets where name = 'import_webhook_secret';
  -- Optional: the branch's anon key, only needed while the function has
  -- JWT verification on (no verify_jwt = false in supabase/config.toml).
  select decrypted_secret into jwt from vault.decrypted_secrets where name = 'import_function_jwt';

  if fn_url is null or secret is null then
    raise warning 'Bulk import: Vault secrets import_function_url / import_webhook_secret are not set';
    return new;
  end if;

  perform net.http_post(
    url     := fn_url,
    headers := jsonb_build_object('Content-Type', 'application/json',
                                  'x-import-secret', secret)
               || case when jwt is not null
                       then jsonb_build_object('Authorization', 'Bearer ' || jwt)
                       else '{}'::jsonb end,
    body    := jsonb_build_object('bucket', new.bucket_id, 'path', new.name),
    timeout_milliseconds := 10000
  );
  return new;
end $$;

drop trigger if exists import_file_uploaded on storage.objects;
create trigger import_file_uploaded
  after insert on storage.objects
  for each row execute function public.on_import_file_uploaded();

-- If a preview branch refuses the trigger above ("must be owner of table
-- objects"), DON'T edit this migration once applied: add a new migration
-- that drops the trigger and use scripts/bulk-import/optional_poller.sql.
-- =====================================================================
-- PART 2. Publish step, matched to public.restaurants in thenugget-development.
--
-- A reviewer confirms fields with verify_import_field(), then
-- publish_import_row() copies the record into public.restaurants.
-- It refuses unless a person has verified:
--   high chairs, kids menu, baby change, wheelchair access
-- and the columns the restaurants table requires are filled:
--   name, cuisine, address, latitude, longitude
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Slug: "Burton's Grill & Bar" -> "burtons-grill-bar".
--    If taken, add the city ("burtons-grill-bar-charlotte"), then a number.
--    >>> CHECK: compare with a few existing slugs (see README) and adjust. <<<
-- ---------------------------------------------------------------------
create or replace function public.import_make_slug(p_name text, p_city text)
returns text
language plpgsql
stable
set search_path = public
as $$
declare
  base text;
  candidate text;
  n int := 2;
  kebab_city text;
begin
  base := trim(both '-' from regexp_replace(
            lower(replace(replace(coalesce(p_name, 'restaurant'), '''', ''), '’', '')),
            '[^a-z0-9]+', '-', 'g'));
  if base = '' then base := 'restaurant'; end if;

  candidate := base;
  if not exists (select 1 from public.restaurants where slug = candidate) then
    return candidate;
  end if;

  kebab_city := trim(both '-' from regexp_replace(lower(coalesce(p_city, '')), '[^a-z0-9]+', '-', 'g'));
  if kebab_city <> '' then
    candidate := base || '-' || kebab_city;
    if not exists (select 1 from public.restaurants where slug = candidate) then
      return candidate;
    end if;
    base := candidate;
  end if;

  loop
    candidate := base || '-' || n;
    exit when not exists (select 1 from public.restaurants where slug = candidate);
    n := n + 1;
  end loop;
  return candidate;
end $$;

-- ---------------------------------------------------------------------
-- 2. Opening hours: importer format -> restaurants.opening_times format.
--
--    The importer stores:
--      {"monday":[{"open":"11:00","close":"22:00"}], "sunday":[], ...}
--
--    >>> CHECK: I haven't seen a real opening_times value yet. Run the
--    query in the README, then change this function to produce the same
--    shape. Until then it passes the importer format through unchanged.
--    Only publish on the BRANCH until this is confirmed. <<<
-- ---------------------------------------------------------------------
create or replace function public.import_hours_to_opening_times(p_hours jsonb)
returns jsonb
language sql
immutable
as $$
  select coalesce(p_hours, '{}'::jsonb);
$$;

-- ---------------------------------------------------------------------
-- 3. Reviewer helper: confirm one field (or correct it and confirm it).
--
--   Amenity:   select verify_import_field('<row id>', 'high_chairs', 'true', 'Justin');
--   Text:      select verify_import_field('<row id>', 'cuisine', '"Seafood"', 'Justin');
--   Keep as is (just confirm): pass null as the value
--              select verify_import_field('<row id>', 'phone', null, 'Justin');
--   Baby change: set the specific toggle (changing_table, baby_change_womens,
--   baby_change_mens or baby_change_unisex), then confirm 'baby_change' with null.
-- ---------------------------------------------------------------------
create or replace function public.verify_import_field(
  p_id uuid, p_field text, p_value jsonb, p_checked_by text)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  text_fields text[] := array['name','cuisine','description','phone','website_url','google_maps_url',
                              'booking_url','image_url','address','city','state','country'];
begin
  if p_value is not null then
    if p_field = any(text_fields) then
      execute format('update public.restaurant_imports set %I = $1 where id = $2', p_field)
        using p_value #>> '{}', p_id;
    elsif p_field = 'price_level' then
      update public.restaurant_imports set price_level = (p_value #>> '{}')::smallint where id = p_id;
    elsif p_field in ('latitude','longitude') then
      execute format('update public.restaurant_imports set %I = $1 where id = $2', p_field)
        using (p_value #>> '{}')::double precision, p_id;
    elsif p_field = 'opening_hours' then
      update public.restaurant_imports set opening_hours = p_value where id = p_id;
    elsif p_field = 'baby_change' then
      raise exception 'Set changing_table / baby_change_womens / baby_change_mens / baby_change_unisex, then confirm baby_change with a null value';
    else
      update public.restaurant_imports
         set amenities = amenities || jsonb_build_object(p_field, (p_value #>> '{}')::boolean)
       where id = p_id;
    end if;
  end if;

  update public.restaurant_imports
     set field_flags = field_flags || jsonb_build_object(p_field, jsonb_build_object(
           'status', 'verified', 'source', 'human', 'by', p_checked_by, 'at', now()))
   where id = p_id;

  if not found then raise exception 'Import row % not found', p_id; end if;
end $$;

-- ---------------------------------------------------------------------
-- 4. Publish one reviewed row into public.restaurants.
--    p_added_by: optional user_profiles.id of the reviewer.
--    Returns the new restaurants.id.
-- ---------------------------------------------------------------------
create or replace function public.publish_import_row(
  p_id uuid, p_checked_by text, p_added_by uuid default null)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  r public.restaurant_imports;
  required text[] := array['high_chairs','kids_menu','baby_change','wheelchair_access'];
  k text;
  a jsonb;
  new_id uuid;
  cols text;
  vals text;
begin
  select * into r from public.restaurant_imports where id = p_id for update;
  if not found then raise exception 'Import row % not found', p_id; end if;
  if r.status not in ('needs_review','verified') then
    raise exception 'Row is "%": only needs_review or verified rows can be published', r.status;
  end if;

  foreach k in array required loop
    if coalesce(r.field_flags -> k ->> 'status', 'missing') <> 'verified' then
      raise exception 'Cannot publish "%": required field "%" has not been verified by a person yet', r.name, k;
    end if;
  end loop;

  if r.name is null or r.cuisine is null or r.address is null
     or r.latitude is null or r.longitude is null then
    raise exception 'Cannot publish "%": name, cuisine, address, latitude and longitude are all required', r.name;
  end if;

  if r.google_place_id is not null
     and exists (select 1 from public.restaurants where google_place_id = r.google_place_id) then
    raise exception 'Cannot publish "%": this Google place is already live', r.name;
  end if;

  a := r.amenities;

  -- restaurants.state was added by a later migration (PR #77). Include it only
  -- if this database has the column, so publishing works either way.
  cols := 'name, slug, cuisine, price_level, address, latitude, longitude, image_url, city, country, google_maps_url, website_url, phone, description, booking_url, google_place_id, opening_times, added_by_user_id, nugget_verified, visible, kids_menu, high_chairs, changing_table, wheelchair_access, outdoor_seating, playground_nearby, kids_coloring, games_available, kids_play_space, kids_potty_toilet, teen_favourite, free_kids_meal, one_pound_kids_meal, baby_change_womens, baby_change_mens, baby_change_unisex, pram_storage, air_conditioning, dog_friendly, vegetarian_options, vegan_options, gluten_free_options, halal, kosher, healthy_options, small_plates, takeaway, quick_service, good_for_groups, fun_quirky, relaxed, buzzy, posh, friendly_staff, tourist_attraction_nearby';
  vals := '($1).name, public.import_make_slug(($1).name, ($1).city), ($1).cuisine, ($1).price_level,
      ($1).address, ($1).latitude, ($1).longitude, ($1).image_url,
      ($1).city, ($1).country, ($1).google_maps_url, ($1).website_url, ($1).phone, ($1).description, ($1).booking_url,
      ($1).google_place_id, public.import_hours_to_opening_times(($1).opening_hours), $3,
      true,
      true,
      coalesce(($2->>''kids_menu'')::boolean, false),
      coalesce(($2->>''high_chairs'')::boolean, false),
      coalesce(($2->>''changing_table'')::boolean, false),
      coalesce(($2->>''wheelchair_access'')::boolean, false),
      coalesce(($2->>''outdoor_seating'')::boolean, false),
      coalesce(($2->>''playground_nearby'')::boolean, false),
      coalesce(($2->>''kids_coloring'')::boolean, false),
      coalesce(($2->>''games_available'')::boolean, false),
      coalesce(($2->>''kids_play_space'')::boolean, false),
      coalesce(($2->>''kids_potty_toilet'')::boolean, false),
      coalesce(($2->>''teen_favourite'')::boolean, false),
      coalesce(($2->>''free_kids_meal'')::boolean, false),
      coalesce(($2->>''one_pound_kids_meal'')::boolean, false),
      coalesce(($2->>''baby_change_womens'')::boolean, false),
      coalesce(($2->>''baby_change_mens'')::boolean, false),
      coalesce(($2->>''baby_change_unisex'')::boolean, false),
      coalesce(($2->>''pram_storage'')::boolean, false),
      coalesce(($2->>''air_conditioning'')::boolean, false),
      coalesce(($2->>''dog_friendly'')::boolean, false),
      coalesce(($2->>''vegetarian_options'')::boolean, false),
      coalesce(($2->>''vegan_options'')::boolean, false),
      coalesce(($2->>''gluten_free_options'')::boolean, false),
      coalesce(($2->>''halal'')::boolean, false),
      coalesce(($2->>''kosher'')::boolean, false),
      coalesce(($2->>''healthy_options'')::boolean, false),
      coalesce(($2->>''small_plates'')::boolean, false),
      coalesce(($2->>''takeaway'')::boolean, false),
      coalesce(($2->>''quick_service'')::boolean, false),
      coalesce(($2->>''good_for_groups'')::boolean, false),
      coalesce(($2->>''fun_quirky'')::boolean, false),
      coalesce(($2->>''relaxed'')::boolean, false),
      coalesce(($2->>''buzzy'')::boolean, false),
      coalesce(($2->>''posh'')::boolean, false),
      coalesce(($2->>''friendly_staff'')::boolean, false),
      coalesce(($2->>''tourist_attraction_nearby'')::boolean, false)';
  if exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'restaurants' and column_name = 'state') then
    cols := cols || ', state';
    vals := vals || ', ($1).state';
  end if;

  execute format('insert into public.restaurants (%s) values (%s) returning id', cols, vals)
    using r, a, p_added_by
    into new_id;

  update public.restaurant_imports
     set status = 'published',
         duplicate_of = new_id::text,
         field_flags = field_flags || jsonb_build_object(
           '_published', jsonb_build_object('by', p_checked_by, 'at', now(), 'restaurant_id', new_id))
   where id = p_id;

  return new_id;
end $$;

revoke all on function public.verify_import_field(uuid, text, jsonb, text) from public, anon;
revoke all on function public.publish_import_row(uuid, text, uuid)          from public, anon;
revoke all on function public.import_make_slug(text, text)                  from public, anon;
