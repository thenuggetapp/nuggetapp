// Supabase Edge Function: import-restaurants
//
// Called automatically when a CSV lands in the "imports" storage bucket
// (see the migration). It:
//   1. reads the CSV and saves each row to restaurant_imports (status "imported")
//   2. for each row: finds it on Google, removes duplicates, fills every
//      form field, asks AI to read the notes, flags what a person must check
//   3. leaves each row as "needs_review" (or "rejected" with a reason)
// Big files are processed in chunks; the function calls itself for the next chunk.
//
// Request bodies:
//   { "bucket": "imports", "path": "charlotte/local-hero.csv" }  -> start a new file
//   { "batch_id": "<uuid>" }                                     -> continue / retry a file

import { createClient } from "npm:@supabase/supabase-js@2";
import { parseCsv } from "./csv.ts";
import { aiEnabled, enrichWithAi, fetchWebsiteText } from "./ai.ts";
import { buildRecord, type SiblingLocation } from "./build.ts";
import { getPlaceDetails, type PlaceDetails, searchPlace } from "./google.ts";
import { AMENITIES, brandKey, normalizeRow, placeIdFromMapsUrl } from "./mapping.ts";

declare const EdgeRuntime: { waitUntil(p: Promise<unknown>): void } | undefined;

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const supabase = createClient(SUPABASE_URL, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false },
});

const CHUNK = Number(Deno.env.get("IMPORT_CHUNK_SIZE") ?? 20);
const CONCURRENCY = Number(Deno.env.get("IMPORT_CONCURRENCY") ?? 4);
const TIME_BUDGET_MS = Number(Deno.env.get("IMPORT_TIME_BUDGET_MS") ?? 100_000);
const SECRET = Deno.env.get("IMPORT_WEBHOOK_SECRET");

// The live restaurants table in thenugget-development, so we don't re-import
// what's already on the map. Set LIVE_RESTAURANTS_TABLE="" to turn this off.
const LIVE_TABLE = Deno.env.get("LIVE_RESTAURANTS_TABLE") ?? "restaurants";
const LIVE_PLACE_ID_COL = Deno.env.get("LIVE_PLACE_ID_COLUMN") ?? "google_place_id";

// Boolean amenity columns that exist on public.restaurants (same keys as AMENITIES).
const LIVE_AMENITY_COLS = Object.keys(AMENITIES);

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "POST only" }, 405);
  if (!SECRET || req.headers.get("x-import-secret") !== SECRET) {
    return json({ error: "unauthorized" }, 401);
  }

  let body: { bucket?: string; path?: string; batch_id?: string };
  try {
    body = await req.json();
  } catch {
    return json({ error: "invalid JSON" }, 400);
  }

  try {
    let batchId = body.batch_id;
    if (!batchId) {
      if (!body.bucket || !body.path) return json({ error: "need bucket+path or batch_id" }, 400);
      const started = await startBatch(body.bucket, body.path);
      if (started.alreadyDone) return json({ batch_id: started.id, message: "file already imported" });
      batchId = started.id;
    }

    const work = processBatch(batchId).catch(async (e) => {
      console.error("batch failed", batchId, e);
      await supabase.from("import_batches").update({ status: "failed", error: String(e) }).eq("id", batchId);
    });
    if (typeof EdgeRuntime !== "undefined") EdgeRuntime.waitUntil(work);
    else await work;

    return json({ batch_id: batchId, status: "processing" }, 202);
  } catch (e) {
    console.error(e);
    return json({ error: String(e instanceof Error ? e.message : e) }, 500);
  }
});

// ---------------------------------------------------------------------
// Step 1: read the CSV into staging
// ---------------------------------------------------------------------
async function startBatch(bucket: string, path: string): Promise<{ id: string; alreadyDone: boolean }> {
  const { data: existing } = await supabase
    .from("import_batches")
    .select("id,status")
    .eq("file_bucket", bucket)
    .eq("file_path", path)
    .maybeSingle();
  if (existing && existing.status !== "failed") return { id: existing.id, alreadyDone: existing.status === "done" };

  const { data: batch, error } = existing
    ? await supabase.from("import_batches").update({ status: "parsing", error: null }).eq("id", existing.id).select().single()
    : await supabase.from("import_batches").insert({ file_bucket: bucket, file_path: path }).select().single();
  if (error) throw error;

  try {
    const { data: file, error: dlErr } = await supabase.storage.from(bucket).download(path);
    if (dlErr) throw dlErr;
    const text = (await file.text()).replace(/^﻿/, "");
    const rows = parseCsv(text);

    // Defaults for the whole file from its folder name, e.g. "charlotte/..." -> city Charlotte
    const folder = path.includes("/") ? path.split("/")[0] : "";
    const folderCity = folder ? folder.replace(/[-_]+/g, " ").replace(/\b\w/g, (c) => c.toUpperCase()) : "";

    const records = rows
      .map((r, i) => {
        const n = normalizeRow(r);
        if (!n.city && folderCity) n.city = folderCity;
        if (!n.source) n.source = path;
        return n.name || n.google_maps_url || n.google_place_id
          ? {
            batch_id: batch.id,
            row_number: i + 2, // +2 = header row + 1-based, so it matches the spreadsheet row
            raw: n,
            name: n.name || null,
            city: n.city || null,
            status: "imported",
          }
          : null;
      })
      .filter((r): r is NonNullable<typeof r> => r !== null);

    if (existing) await supabase.from("restaurant_imports").delete().eq("batch_id", batch.id);
    for (let i = 0; i < records.length; i += 500) {
      const { error: insErr } = await supabase.from("restaurant_imports").insert(records.slice(i, i + 500));
      if (insErr) throw insErr;
    }
    await supabase.from("import_batches").update({ status: "processing", total_rows: records.length }).eq("id", batch.id);
    return { id: batch.id, alreadyDone: false };
  } catch (e) {
    await supabase.from("import_batches").update({ status: "failed", error: String(e) }).eq("id", batch.id);
    throw e;
  }
}

// ---------------------------------------------------------------------
// Step 2: enrich rows in chunks
// ---------------------------------------------------------------------
async function processBatch(batchId: string) {
  const started = Date.now();

  // Rows left "processing" by a crashed run more than 10 minutes ago go back in the queue.
  await supabase
    .from("restaurant_imports")
    .update({ status: "imported" })
    .eq("batch_id", batchId)
    .eq("status", "processing")
    .lt("updated_at", new Date(Date.now() - 10 * 60_000).toISOString());

  while (Date.now() - started < TIME_BUDGET_MS) {
    const { data: rows, error } = await supabase.rpc("claim_import_rows", { p_batch: batchId, p_limit: CHUNK });
    if (error) throw error;
    if (!rows || rows.length === 0) {
      await finishIfDone(batchId);
      return;
    }
    await runPool(rows, CONCURRENCY, processRow);
  }
  // Out of time: hand the rest to a fresh invocation.
  await fetch(`${SUPABASE_URL}/functions/v1/import-restaurants`, {
    method: "POST",
    headers: { "Content-Type": "application/json", "x-import-secret": SECRET! },
    body: JSON.stringify({ batch_id: batchId }),
  });
}

async function finishIfDone(batchId: string) {
  const { count } = await supabase
    .from("restaurant_imports")
    .select("id", { count: "exact", head: true })
    .eq("batch_id", batchId)
    .in("status", ["imported", "processing"]);
  if (!count) {
    await supabase.from("import_batches").update({ status: "done", finished_at: new Date().toISOString() }).eq("id", batchId);
  }
}

interface ImportRow {
  id: string;
  batch_id: string;
  raw: Record<string, string>;
}

async function processRow(row: ImportRow) {
  try {
    const csv = row.raw;

    // a) Find it on Google
    let placeId = csv.google_place_id || placeIdFromMapsUrl(csv.google_maps_url) || null;
    let matchNote: string | undefined;
    if (!placeId && csv.name) {
      const query = [csv.name, csv.address, csv.city, csv.country].filter(Boolean).join(", ");
      const hit = await searchPlace(query);
      if (hit) placeId = hit.id;
      if (hit && !csv.address) {
        matchNote = `Matched by name + city only ("${hit.name}", ${hit.address}). Check it's the right branch.`;
      }
    }

    // b) Duplicates: already in staging, or already live on the map
    if (placeId) {
      const dup = await findDuplicate(placeId, row.id);
      if (dup) {
        await update(row.id, {
          status: "rejected",
          reject_reason: `duplicate (${dup.where})`,
          duplicate_of: dup.id,
          google_place_id: null,
          name: csv.name || null,
        });
        return;
      }
    }

    // c) Full details
    let details: PlaceDetails | null = null;
    if (placeId) details = await getPlaceDetails(placeId);

    if (details?.businessStatus === "CLOSED_PERMANENTLY") {
      await update(row.id, {
        status: "rejected",
        reject_reason: "permanently closed on Google",
        name: details.displayName?.text ?? csv.name,
        google_place_id: null,
      });
      return;
    }

    // d) Same name + city already live? (older listings may have no Google place ID)
    const possibleDuplicate = await findLiveNameMatch(details?.displayName?.text ?? csv.name, csv.name, csv.city);

    // e) Another location of the same chain we already have?
    const sibling = await findSibling(details?.displayName?.text ?? csv.name, placeId, row.id);

    // f) AI reads the notes (+ the restaurant's own website if enabled)
    let ai = null;
    if (aiEnabled()) {
      try {
        const websiteText = await fetchWebsiteText(details?.websiteUri ?? csv.website_url ?? null);
        ai = await enrichWithAi({
          name: details?.displayName?.text ?? csv.name,
          city: csv.city || null,
          notes: [csv.notes, csv.description].filter(Boolean).join("\n"),
          websiteText,
          recommendedBy: csv.recommended_by || null,
        });
      } catch (e) {
        console.warn("AI step skipped for", row.id, e);
      }
    }

    // g) Build and save
    const rec = buildRecord({ csv, details, matchNote, possibleDuplicate, ai, sibling });
    const { error } = await supabase
      .from("restaurant_imports")
      .update({ ...rec, status: "needs_review", error: null })
      .eq("id", row.id);

    if (error?.code === "23505") {
      // Two rows in the same file were the same place; the other one got there first.
      await update(row.id, { status: "rejected", reject_reason: "duplicate (same file)", google_place_id: null });
    } else if (error) {
      throw error;
    }
  } catch (e) {
    console.error("row failed", row.id, e);
    await update(row.id, { status: "error", error: String(e instanceof Error ? e.message : e).slice(0, 1000) });
  }
}

async function findDuplicate(placeId: string, selfId: string): Promise<{ id: string; where: string } | null> {
  const { data } = await supabase
    .from("restaurant_imports")
    .select("id,status")
    .eq("google_place_id", placeId)
    .neq("id", selfId)
    .not("status", "in", "(rejected,error)")
    .limit(1);
  if (data?.length) return { id: data[0].id, where: `already in import queue as ${data[0].status}` };

  if (LIVE_TABLE) {
    const { data: live, error } = await supabase.from(LIVE_TABLE).select("id").eq(LIVE_PLACE_ID_COL, placeId).limit(1);
    if (error) console.warn("live-table dedupe skipped:", error.message);
    if (live?.length) return { id: String(live[0].id), where: "already live on the map" };
  }
  return null;
}

/** Escape % and _ so a restaurant name can be used in an ILIKE pattern. */
const likeEscape = (v: string) => v.replace(/[\\%_]/g, (c) => `\\${c}`);

async function findLiveNameMatch(
  googleName: string | undefined,
  listName: string | undefined,
  city: string | undefined,
): Promise<string | undefined> {
  if (!LIVE_TABLE || !city) return undefined;
  const names = [...new Set([googleName, listName].filter(Boolean) as string[])];
  for (const n of names) {
    const { data, error } = await supabase
      .from(LIVE_TABLE)
      .select("id,name,address,slug")
      .ilike("name", likeEscape(n))
      .ilike("city", likeEscape(city))
      .limit(3);
    if (error) {
      console.warn("live name check skipped:", error.message);
      return undefined;
    }
    if (data?.length) {
      const list = data.map((r) => `${r.name} (${r.address}, slug ${r.slug})`).join("; ");
      return `A restaurant with this name is already live in ${city}: ${list}. ` +
        `Reject if it's the same place; keep if it's another branch.`;
    }
  }
  return undefined;
}

async function findSibling(
  name: string | undefined,
  placeId: string | null,
  selfId: string,
): Promise<SiblingLocation | null> {
  const key = brandKey(name);
  if (!key || key.length < 3) return null;
  const firstWord = likeEscape(key.split(" ")[0]);

  // 1. Another location already in the import queue
  const { data } = await supabase
    .from("restaurant_imports")
    .select("id,name,cuisine,website_url,price_level,amenities,google_place_id,status")
    .ilike("name", `%${firstWord}%`)
    .in("status", ["needs_review", "verified", "published"])
    .neq("id", selfId)
    .limit(20);
  const match = (data ?? []).find((r) => brandKey(r.name) === key && r.google_place_id !== placeId);
  if (match) {
    return {
      id: match.id,
      name: match.name,
      cuisine: match.cuisine,
      website_url: match.website_url,
      price_level: match.price_level,
      amenities: match.amenities ?? {},
    };
  }

  // 2. Another location already live on the map
  if (!LIVE_TABLE) return null;
  const { data: live, error } = await supabase
    .from(LIVE_TABLE)
    .select(["id", "name", "cuisine", "website_url", "price_level", LIVE_PLACE_ID_COL, ...LIVE_AMENITY_COLS].join(","))
    .ilike("name", `%${firstWord}%`)
    .limit(20);
  if (error) {
    console.warn("live sibling check skipped:", error.message);
    return null;
  }
  const rows = (live ?? []) as unknown as Record<string, unknown>[];
  const liveMatch = rows.find((r) => brandKey(r.name as string) === key && r[LIVE_PLACE_ID_COL] !== placeId);
  if (!liveMatch) return null;
  // Live columns default to false, so false may just mean "never filled in".
  // Only copy the toggles that are switched ON.
  const amenities: Record<string, boolean> = {};
  for (const k of LIVE_AMENITY_COLS) if (liveMatch[k] === true) amenities[k] = true;
  return {
    id: String(liveMatch.id),
    name: (liveMatch.name as string) ?? null,
    cuisine: (liveMatch.cuisine as string) ?? null,
    website_url: (liveMatch.website_url as string) ?? null,
    price_level: (liveMatch.price_level as number) ?? null,
    amenities,
  };
}

async function update(id: string, patch: Record<string, unknown>) {
  const { error } = await supabase.from("restaurant_imports").update(patch).eq("id", id);
  if (error) console.error("update failed", id, error);
}

async function runPool<T>(items: T[], n: number, fn: (t: T) => Promise<void>) {
  let i = 0;
  const workers = Array.from({ length: Math.min(n, items.length) }, async () => {
    while (i < items.length) await fn(items[i++]);
  });
  await Promise.all(workers);
}

function json(obj: unknown, status = 200) {
  return new Response(JSON.stringify(obj), { status, headers: { "Content-Type": "application/json" } });
}
