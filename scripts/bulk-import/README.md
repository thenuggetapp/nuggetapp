# Bulk import (feature/bulk-import)

Upload a CSV of restaurants and the "Restaurant Information" form fills itself in: Basic Info, Location (including State), Opening Hours and Amenities. A person checks what's flagged, then publishes into `public.restaurants`.

This follows Faith's Supabase + GitHub process:
- no SQL on **main PRODUCTION**
- every database change is a migration in a PR
- testing happens on the PR's **preview branch**

---

## What's in this change

| Path in the repo | What it is |
|---|---|
| `supabase/migrations/<timestamp>_bulk_import.sql` | Created with `supabase migration new bulk_import`; contents from `BULK_IMPORT_MIGRATION.sql`. Adds new tables and functions only, and **does not alter `restaurants`** |
| `supabase/functions/import-restaurants/` | The importer (Edge Function) and its unit tests |
| `scripts/bulk-import/restaurant_import_template.csv` | CSV format, pre-filled with the Charlotte Local Hero list |
| `scripts/bulk-import/optional_poller.sql` | Backup start-up method, only if the upload trigger isn't allowed |
| `scripts/bulk-import/db-test/` | Runs the migration against a copy of the `restaurants` table on your laptop |

**Secrets:** none are in these files. Keys are set on the preview branch in the Supabase dashboard, never committed.

---

## Step 0: Baseline (Faith, before anything else)

`supabase/migrations` exists, but it doesn't fully rebuild today's database. For example, `restaurants.booking_url` and `restaurants.owner_verified` exist live but no migration creates them. Per Faith's instructions, the baseline has to be captured (e.g. `supabase db pull`) and committed to `main` **before** this PR. Otherwise the preview branch's `restaurants` table won't match the live one.

Wait for Faith's go-ahead before Step 1.

---

## Step 1: Make the GitHub branch
```bash
git clone https://github.com/thenuggetapp/nuggetapp.git   # first time only
cd nuggetapp
git checkout main
git pull
git checkout -b feature/bulk-import
```

## Step 2: Add the migration (Supabase CLI)
```bash
supabase migration new bulk_import
```
This creates an empty file like `supabase/migrations/20261120153000_bulk_import.sql`. Open it, paste in **all** of `BULK_IMPORT_MIGRATION.sql`, and save.

## Step 3: Add the importer files
Copy into the repo, keeping the same paths:
- `supabase/functions/import-restaurants/` (whole folder)
- `scripts/bulk-import/` (whole folder)

If the baseline step created `supabase/config.toml`, add this at the bottom:
```toml
[functions.import-restaurants]
verify_jwt = false
```
The importer checks its own secret, so it doesn't need Supabase's login-token check.

## Step 4: Run the tests (optional, recommended)
```bash
cd supabase/functions/import-restaurants && deno test --allow-read && cd -
cd scripts/bulk-import/db-test && npm install && node db_test.mjs && cd -
```

## Step 5: Commit, push, open a draft PR
```bash
git add supabase/migrations/*_bulk_import.sql supabase/functions/import-restaurants scripts/bulk-import
git status          # check: no .env, no keys, nothing unexpected
git commit -m "Add bulk restaurant import (staging table, review queue, importer function)"
git push -u origin feature/bulk-import
```
Then on GitHub: **Compare & pull request → Create draft pull request.** Because the PR changes files in `supabase/`, Supabase creates a preview branch automatically.

## Step 6: Find the preview branch
- Supabase → thenugget-development → the **branch dropdown** at the top → pick the branch named after `feature/bulk-import`.
- **No database?** Three preview branches are probably already open. Tell Faith.
- Check that **Table Editor** shows `restaurants`, `restaurant_imports` and `import_batches`, and **Storage** shows `imports`.
- Note the preview branch's **project ref** (in the address bar after `/project/`).

> ⚠️ Before running anything: the top bar must show your **preview branch**, never "main PRODUCTION".

## Step 7: Set up the preview branch (dashboard only, no files)
**Edge Functions → Secrets** (preview branch selected):

| Name | Value |
|---|---|
| `GOOGLE_PLACES_API_KEY` | the same Google key the site's `google-places` function uses (ask Faith) |
| `IMPORT_WEBHOOK_SECRET` | a random string: `openssl rand -hex 32` |
| `ANTHROPIC_API_KEY` | optional: turns on the AI that reads the notes |
| `AI_READ_WEBSITE` | `true` (optional) |

**Edge Functions**: check `import-restaurants` is listed. If it isn't:
```bash
supabase functions deploy import-restaurants --no-verify-jwt --project-ref PREVIEW_REF
```

**SQL Editor** (preview branch only): tell the upload trigger where the importer is.
```sql
select vault.create_secret('https://PREVIEW_REF.supabase.co/functions/v1/import-restaurants', 'import_function_url');
select vault.create_secret('SAME-RANDOM-STRING-AS-IMPORT_WEBHOOK_SECRET', 'import_webhook_secret');
-- Only if the importer logs show "Invalid JWT" (function deployed with login check on):
select vault.create_secret('PREVIEW-BRANCH-ANON-KEY', 'import_function_jwt');
```
These are secrets, so they're set here and never put in a migration.

## Step 8: Test with the Charlotte list
1. Preview branch → **Storage → imports** → new folder `charlotte` → upload `restaurant_import_template.csv`.
2. After about a minute, in the SQL Editor:
   ```sql
   select * from import_batch_summary order by created_at desc;
   select * from import_review_queue;
   ```
3. Check: the right branch was matched for each chain (Burton's, Famous Toastery, Duckworth's, Suffolk Punch); hours; state = NC; AI picked up crayons, play area and kids eat free; high chairs and baby change show as "missing" (expected).
4. Review and publish one restaurant:
   ```sql
   select verify_import_field('ROW_ID', 'high_chairs', 'true', 'Justin');
   select verify_import_field('ROW_ID', 'kids_menu', null, 'Justin');            -- confirm as-is
   select verify_import_field('ROW_ID', 'baby_change_womens', 'true', 'Justin');
   select verify_import_field('ROW_ID', 'baby_change', null, 'Justin');
   select verify_import_field('ROW_ID', 'wheelchair_access', null, 'Justin');
   select publish_import_row('ROW_ID', 'Justin');
   ```
5. Check the new row in **Table Editor → restaurants** (preview branch).

**If nothing happens:** Edge Functions → import-restaurants → **Logs**.

| You see | Fix |
|---|---|
| `unauthorized` | `IMPORT_WEBHOOK_SECRET` and the `import_webhook_secret` Vault value differ |
| `Invalid JWT` | Add `import_function_jwt` (Step 7) or `verify_jwt = false` (Step 3) |
| Nothing at all | The trigger didn't fire. Check the Vault secrets |
| `GOOGLE_PLACES_API_KEY is not set` / `Google Places 403` | The secret is missing on the branch, or Places API (New) is off for that key |

Undo a file: `select rollback_import_batch('BATCH_ID');`

## Step 9: Fixing things
Every push re-runs **new** migrations on the preview branch. If the bulk import migration needs a change, **don't edit it**. Run `supabase migration new fix_bulk_import_<what>` and put the fix there. Function code (`supabase/functions/...`) can be edited freely.

## Step 10: Going live (with Faith, never alone)
1. Mark the PR "Ready for review"; walk Faith through the preview branch results.
2. Before anything goes to the live site, confirm with Faith the **opening_times** format (`publish_import_row` currently copies the importer's format) and the **slug** style.
3. Faith reviews and merges. Merging doesn't change the live database; the live rollout is planned together, with a backup first.
4. After merge or close, the preview database is removed automatically. Don't leave the PR open for weeks.
