// Run: cd scripts/bulk-import/db-test && npm install && node db_test.mjs   (no Supabase needed)
// End-to-end database test: real restaurants DDL + both migrations, in PGlite.
import { PGlite } from "@electric-sql/pglite";
import { pg_trgm } from "@electric-sql/pglite/contrib/pg_trgm";
import { readFileSync } from "node:fs";

const MIGRATION = new URL("../../../BULK_IMPORT_MIGRATION.sql", import.meta.url).pathname;
const HERE = new URL("./fixtures/", import.meta.url).pathname;
const db = new PGlite({ extensions: { pg_trgm } });
let pass = 0;
const ok = (cond, msg) => { if (!cond) throw new Error("FAIL: " + msg); pass++; console.log("  ok -", msg); };
const expectError = async (sql, params, includes, msg) => {
  try { await db.query(sql, params); } catch (e) { ok(String(e.message).includes(includes), `${msg} (${e.message})`); return; }
  throw new Error("FAIL: expected error: " + msg);
};

// ---- Supabase stand-ins (storage, vault, pg_net, roles) ----
await db.exec(`
  create extension pg_trgm;
  create role anon; create role authenticated;
  create schema extensions; create schema storage; create schema vault; create schema net;
  create table storage.buckets (id text primary key, name text, public boolean);
  create table storage.objects (id uuid default gen_random_uuid(), bucket_id text, name text, owner_id text);
  create table vault.decrypted_secrets (name text, decrypted_secret text);
  create table net.calls (url text, headers jsonb, body jsonb);
  create function net.http_post(url text, headers jsonb, body jsonb, timeout_milliseconds int default 5000)
    returns bigint language sql as $$ insert into net.calls values (url, headers, body); select 1::bigint $$;
  create table public.user_profiles (id uuid primary key);
  create table public.restaurant_audit (op text, at timestamptz default now());
  create function public.audit_restaurant_changes() returns trigger language plpgsql as
    $$ begin insert into public.restaurant_audit(op) values (tg_op); return coalesce(new, old); end $$;
`);

// ---- Your real restaurants table (+ the state column from PR #77's migration) ----
await db.exec(readFileSync(HERE + "restaurants_ddl.sql", "utf8").replace(/TABLESPACE pg_default/gi, ""));
if (!process.env.NO_STATE) await db.exec("alter table public.restaurants add column if not exists state text;");
console.log(process.env.NO_STATE ? "(testing WITHOUT a state column)" : "(testing WITH a state column)");
console.log("restaurants table created from your DDL");

// ---- The bulk import migration ----
await db.exec(readFileSync(MIGRATION, "utf8")
  .replace(/create extension if not exists pg_net with schema extensions;/, ""));
console.log("bulk import migration ran\n");

// 1. Upload trigger
await db.exec(`insert into vault.decrypted_secrets values
  ('import_function_url','https://branch.supabase.co/functions/v1/import-restaurants'),
  ('import_webhook_secret','s3cret');`);
await db.exec(`insert into storage.objects (bucket_id, name) values ('imports','charlotte/list.csv'), ('imports','notes.txt'), ('avatars','x.csv');`);
const calls = (await db.query(`select * from net.calls`)).rows;
ok(calls.length === 1, "CSV upload to 'imports' starts the importer (other files ignored)");
ok(calls[0].body.path === "charlotte/list.csv" && calls[0].headers["x-import-secret"] === "s3cret", "trigger sends path + secret");
ok(!("Authorization" in calls[0].headers), "no Authorization header unless import_function_jwt is set");
await db.exec(`insert into vault.decrypted_secrets values ('import_function_jwt','anon.jwt.key');
               insert into storage.objects (bucket_id, name) values ('imports','charlotte/second.csv');`);
const call2 = (await db.query(`select * from net.calls where body->>'path' = 'charlotte/second.csv'`)).rows[0];
ok(call2.headers.Authorization === "Bearer anon.jwt.key", "sends Authorization when import_function_jwt is set");

// 2. Staging rows as the function writes them
const rec = JSON.parse(readFileSync(HERE + "burtons_record.json", "utf8"));
const batch = (await db.query(`insert into import_batches (file_bucket, file_path) values ('imports','charlotte/list.csv') returning id`)).rows[0].id;
await db.query(`insert into restaurant_imports (batch_id, row_number, raw, name, city) values ($1,2,'{}',$2,'Charlotte'), ($1,3,'{}','Kura','Charlotte')`, [batch, rec.name]);
const claimed = (await db.query(`select * from claim_import_rows($1, 10)`, [batch])).rows;
ok(claimed.length === 2 && claimed.every((r) => r.status === "processing"), "claim_import_rows locks rows");
const burtons = claimed.find((r) => r.row_number === 2).id;
const cols = Object.keys(rec);
await db.query(
  `update restaurant_imports set ${cols.map((c, i) => `${c} = $${i + 2}`).join(", ")}, status = 'needs_review' where id = $1`,
  [burtons, ...cols.map((c) => (typeof rec[c] === "object" && rec[c] !== null ? JSON.stringify(rec[c]) : rec[c]))],
);

// 3. Review queue
const q = (await db.query(`select * from import_review_queue`)).rows;
ok(q.length === 1 && q[0].missing_fields.includes("high_chairs") && q[0].missing_fields.includes("baby_change"),
  `review queue shows missing: ${q[0].missing_fields.join(", ")}`);

// 4. Publish blocked until a person verifies
await expectError(`select publish_import_row($1,'Justin')`, [burtons], 'required field "high_chairs"', "publish refused before review");

await db.query(`select verify_import_field($1,'high_chairs','true','Justin')`, [burtons]);
await db.query(`select verify_import_field($1,'kids_menu',null,'Justin')`, [burtons]);
await db.query(`select verify_import_field($1,'baby_change_womens','true','Justin')`, [burtons]);
await expectError(`select verify_import_field($1,'baby_change','true','Justin')`, [burtons], "Set changing_table", "baby_change needs a specific toggle");
await db.query(`select verify_import_field($1,'baby_change',null,'Justin')`, [burtons]);
await db.query(`select verify_import_field($1,'wheelchair_access',null,'Justin')`, [burtons]);
await db.query(`select verify_import_field($1,'cuisine','"Seafood & Steak"','Justin')`, [burtons]);

const newId = (await db.query(`select publish_import_row($1,'Justin') as id`, [burtons])).rows[0].id;
const live = (await db.query(`select * from restaurants where id = $1`, [newId])).rows[0];
ok(live.name === "Burton's Grill & Bar" && live.slug === "burtons-grill-bar", `published with slug "${live.slug}"`);
ok(live.cuisine === "Seafood & Steak", "reviewer correction to cuisine carried over");
ok(Number(live.latitude) === 35.0567 && live.city === "Charlotte" && live.country === "United States", "location fields");
ok(process.env.NO_STATE ? !("state" in live) : live.state === "NC", process.env.NO_STATE ? "publishes fine without a state column" : "state NC filled when the column exists");
ok(live.phone && live.website_url && live.google_maps_url && live.google_place_id === "ChIJburtons" && live.price_level === 2, "basic info fields");
ok(live.kids_menu && live.high_chairs && live.kids_coloring && live.games_available && live.takeaway && live.outdoor_seating && live.wheelchair_access && live.baby_change_womens, "amenity toggles ON");
ok(!live.changing_table && !live.dog_friendly && !live.posh, "unknown amenities default OFF");
ok(live.nugget_verified === true && live.visible === true, "nugget_verified + visible");
ok(live.opening_times.monday[0].open === "11:00", "opening_times copied (format still to confirm)");
ok(live.description.includes("Triangle"), "description");
const audit = (await db.query(`select count(*)::int n from restaurant_audit`)).rows[0].n;
ok(audit === 1, "your audit trigger still fires on insert");
const after = (await db.query(`select status, duplicate_of from restaurant_imports where id=$1`, [burtons])).rows[0];
ok(after.status === "published" && after.duplicate_of === newId, "import row marked published with link to restaurant");

// 5. Can't publish the same place twice; same-name branch gets a city slug
await db.query(`update restaurant_imports set status='needs_review' where id=$1`, [burtons]);
await expectError(`select publish_import_row($1,'Justin')`, [burtons], "already live", "same Google place can't be published twice");
await db.query(`update restaurant_imports set status='published' where id=$1`, [burtons]);
ok((await db.query(`select import_make_slug('Burton''s Grill & Bar','Charlotte') s`)).rows[0].s === "burtons-grill-bar-charlotte", "second branch slug adds city");
await db.query(`insert into restaurants (name,slug,cuisine,address,latitude,longitude) values ('x','burtons-grill-bar-charlotte','x','x',0,0)`);
ok((await db.query(`select import_make_slug('Burton''s Grill & Bar','Charlotte') s`)).rows[0].s === "burtons-grill-bar-charlotte-2", "third branch slug adds a number");

// 6. Missing required restaurant columns blocks publish
const kura = claimed.find((r) => r.row_number === 3).id;
await db.query(`update restaurant_imports set status='needs_review' where id=$1`, [kura]);
for (const f of ["high_chairs", "kids_menu", "baby_change", "wheelchair_access"]) await db.query(`select verify_import_field($1,$2,null,'J')`, [kura, f]);
await expectError(`select publish_import_row($1,'Justin')`, [kura], "are all required", "publish refused when cuisine/address/coords missing");

// 7. Undo
const removed = (await db.query(`select rollback_import_batch($1) n`, [batch])).rows[0].n;
ok(removed === 1, "rollback removes unpublished rows only (published one kept)");
ok((await db.query(`select status from import_batches where id=$1`, [batch])).rows[0].status === "rolled_back", "batch marked rolled_back");
ok((await db.query(`select count(*)::int n from import_batch_summary`)).rows[0].n === 1, "batch summary view works");

console.log(`\nALL ${pass} CHECKS PASSED`);

// ---- DEV clean-up script removes every bulk import object, nothing else ----
{
  const before = (await db.query(`select count(*)::int n from restaurants`)).rows[0].n;
  await db.exec(`create table vault.secrets (name text);`);
  await db.exec(`delete from storage.objects where bucket_id = 'imports';`);
  await db.exec(readFileSync(new URL("../dev_cleanup.sql", import.meta.url), "utf8"));
  const left = (await db.query(`select count(*)::int n from pg_class c join pg_namespace n on n.oid=c.relnamespace
     where n.nspname='public' and c.relname in ('restaurant_imports','import_batches','import_review_queue','import_batch_summary')`)).rows[0].n;
  const fns = (await db.query(`select count(*)::int n from pg_proc where proname in
     ('publish_import_row','verify_import_field','claim_import_rows','rollback_import_batch','import_make_slug','import_hours_to_opening_times','import_touch_updated_at','on_import_file_uploaded')`)).rows[0].n;
  const after = (await db.query(`select count(*)::int n from restaurants`)).rows[0].n;
  const trg = (await db.query(`select count(*)::int n from pg_trigger where tgname='import_file_uploaded'`)).rows[0].n;
  console.log("cleanup:", { left, fns, trg, before, after });
  if (left || fns || trg || before !== after) throw new Error("FAIL: cleanup");
  console.log("  ok - DEV clean-up removes all bulk import objects and leaves restaurants untouched");
}
