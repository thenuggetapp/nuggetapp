import { deepStrictEqual as assertEquals, ok as assert } from "node:assert";
import { parseCsv } from "./csv.ts";
import { parseAiJson } from "./ai.ts";
import { buildRecord } from "./build.ts";
import type { PlaceDetails } from "./google.ts";
import {
  brandKey,
  hoursFromGoogle,
  nameSimilarity,
  normalizeRow,
  parseBool,
  parsePriceLevel,
  placeIdFromMapsUrl,
} from "./mapping.ts";

const TEMPLATE = new URL("../../../scripts/bulk-import/restaurant_import_template.csv", import.meta.url);

Deno.test("template CSV parses and normalizes", async () => {
  const rows = parseCsv(await Deno.readTextFile(TEMPLATE));
  assertEquals(rows.length, 9);
  const r = normalizeRow(rows[0]);
  assertEquals(r.name, "Burton's Grill & Bar");
  assertEquals(r.kids_menu, "yes");
  assert(r.notes.includes("Triangle"));
});

Deno.test("messy headers map to our fields", () => {
  const r = normalizeRow({
    "﻿Restaurant Name": "Kura",
    "Website": "kurasushi.com",
    "Why it's family friendly": "robots!",
    "High chair": "Y",
    "Town": "Charlotte",
  });
  assertEquals(r, {
    name: "Kura",
    website_url: "kurasushi.com",
    notes: "robots!",
    high_chairs: "Y",
    city: "Charlotte",
  });
});

Deno.test("small parsers", () => {
  assertEquals(parseBool("Yes"), true);
  assertEquals(parseBool("n"), false);
  assertEquals(parseBool(""), null);
  assertEquals(parseBool("maybe"), null);
  assertEquals(parsePriceLevel("££"), 2);
  assertEquals(parsePriceLevel("PRICE_LEVEL_EXPENSIVE"), 3);
  assertEquals(parsePriceLevel("PRICE_LEVEL_VERY_EXPENSIVE"), 4);
  assertEquals(parsePriceLevel("PRICE_LEVEL_INEXPENSIVE"), 1);
  assertEquals(parsePriceLevel("4"), 4);
  assertEquals(placeIdFromMapsUrl("https://www.google.com/maps/search/?api=1&query=x&query_place_id=ChIJabc-123"), "ChIJabc-123");
  assertEquals(brandKey("Burton's Grill & Bar - Blakeney"), brandKey("Burtons Grill & Bar"));
  assert(nameSimilarity("Duckworth's Uptown", "Duckworth's Grill & Taphouse - Uptown") >= 0.5);
  assert(nameSimilarity("Southern Pecan", "Pizza Hut") < 0.5);
});

Deno.test("Google hours -> Opening Hours tab", () => {
  const h = hoursFromGoogle([
    { open: { day: 1, hour: 11, minute: 0 }, close: { day: 1, hour: 22, minute: 0 } },
    { open: { day: 6, hour: 9 }, close: { day: 6, hour: 14, minute: 30 } },
    { open: { day: 6, hour: 17 }, close: { day: 6, hour: 23 } },
  ])!;
  assertEquals(Object.keys(h)[0], "monday");
  assertEquals(h.monday, [{ open: "11:00", close: "22:00" }]);
  assertEquals(h.saturday.length, 2);
  assertEquals(h.sunday, []); // closed
  const always = hoursFromGoogle([{ open: { day: 0, hour: 0, minute: 0 } }])!;
  assertEquals(always.wednesday, [{ open: "00:00", close: "23:59" }]);
});

const fakeGoogle: PlaceDetails = {
  id: "ChIJduck",
  displayName: { text: "Duckworth's Grill & Taphouse - Uptown" },
  formattedAddress: "330 N Tryon St, Charlotte, NC 28202, USA",
  addressComponents: [
    { longText: "Charlotte", shortText: "Charlotte", types: ["locality", "political"] },
    { longText: "United States", shortText: "US", types: ["country", "political"] },
  ],
  location: { latitude: 35.229, longitude: -80.841 },
  internationalPhoneNumber: "+1 704-979-3825",
  websiteUri: "https://www.duckworths.com/",
  googleMapsUri: "https://maps.google.com/?cid=1",
  regularOpeningHours: { periods: [{ open: { day: 3, hour: 11 }, close: { day: 3, hour: 23 } }] },
  priceLevel: "PRICE_LEVEL_MODERATE",
  primaryType: "american_restaurant",
  businessStatus: "OPERATIONAL",
  menuForChildren: true,
  outdoorSeating: true,
  accessibilityOptions: { wheelchairAccessibleEntrance: true },
};

Deno.test("full record: Google + list + AI", () => {
  const csv = normalizeRow({
    name: "Duckworth's Uptown",
    city: "Charlotte",
    recommended_by: "Charlotte Local Hero",
    notes: "kids eat free all day on Wednesdays",
    free_kids_meal: "yes",
    kids_menu: "no", // the list disagrees with Google on purpose
  });
  const ai = parseAiJson(
    'Here you go: {"amenities":{"free_kids_meal":{"value":true,"evidence":"kids eat free all day on Wednesdays"},"made_up_key":{"value":true}},"description":"Kids eat free on Wednesdays."}',
  );
  const rec = buildRecord({ csv, details: fakeGoogle, ai, sibling: null });

  // Basic Info + Location filled from Google
  assertEquals(rec.name, "Duckworth's Grill & Taphouse - Uptown");
  assertEquals(rec.cuisine, "American");
  assertEquals(rec.price_level, 2);
  assertEquals(rec.city, "Charlotte");
  assertEquals(rec.country, "United States");
  assertEquals(rec.latitude, 35.229);
  assertEquals(rec.field_flags.phone.status, "verified");
  // Opening Hours
  assertEquals(rec.opening_hours!.wednesday, [{ open: "11:00", close: "23:00" }]);
  assertEquals(rec.opening_hours!.monday, []);
  // Amenities: list beats Google, conflict noted, all needs_check
  assertEquals(rec.amenities.kids_menu, false);
  assert(rec.field_flags.kids_menu.note!.includes("sources disagree"));
  assertEquals(rec.amenities.free_kids_meal, true);
  assertEquals(rec.field_flags.free_kids_meal.status, "needs_check");
  assertEquals(rec.amenities.wheelchair_access, true);
  assert(!("made_up_key" in rec.amenities));
  // Required fields nobody answered are "missing"
  assertEquals(rec.field_flags.high_chairs.status, "missing");
  assertEquals(rec.field_flags.baby_change.status, "missing");
  // Description from AI, flagged
  assertEquals(rec.description, "Kids eat free on Wednesdays.");
  assertEquals(rec.field_flags.description.source, "ai");
  assertEquals(rec.recommended_by, "Charlotte Local Hero");
  // Never auto-sets Nugget Verified
  assert(!("nugget_verified" in rec.amenities));
});

Deno.test("no Google match: keeps list data, flags it", () => {
  const csv = normalizeRow({ name: "Tiny Cafe", city: "Leeds", website: "tinycafe.co.uk", notes: "has crayons" });
  const rec = buildRecord({ csv, details: null, ai: null, sibling: null });
  assertEquals(rec.name, "Tiny Cafe");
  assertEquals(rec.website_url, "https://tinycafe.co.uk/");
  assertEquals(rec.field_flags.google_match.status, "missing");
  assertEquals(rec.field_flags.latitude.status, "missing");
  assertEquals(rec.description, "has crayons");
});

Deno.test("chain: second location copies brand fields as needs_check", () => {
  const csv = normalizeRow({ name: "Famous Toastery", city: "Charlotte" });
  const rec = buildRecord({
    csv,
    details: { ...fakeGoogle, id: "ChIJtoast2", displayName: { text: "Famous Toastery" }, primaryType: undefined, menuForChildren: undefined },
    ai: null,
    sibling: {
      id: "abc",
      name: "Famous Toastery",
      cuisine: "Breakfast",
      website_url: null,
      price_level: 2,
      amenities: { kids_menu: true, high_chairs: true, changing_table: true },
    },
  });
  assertEquals(rec.cuisine, "Breakfast");
  assertEquals(rec.field_flags.cuisine.source, "copied");
  assertEquals(rec.amenities.high_chairs, true);
  assertEquals(rec.field_flags.high_chairs.source, "copied");
  // Per-location fields are NOT copied
  assert(!("changing_table" in rec.amenities));
  assertEquals(rec.field_flags.baby_change.status, "missing");
});

Deno.test("CSV reader: quotes, commas, newlines, CRLF", () => {
  const rows = parseCsv('﻿name,notes\r\n"Kura","robots, ""conveyor"" belt\nfun"\r\nWhite Duck,play area\r\n,\r\n');
  assertEquals(rows, [
    { name: "Kura", notes: 'robots, "conveyor" belt\nfun' },
    { name: "White Duck", notes: "play area" },
  ]);
});

Deno.test("matches the live restaurants table: column names, possible duplicate, required cuisine", () => {
  const r = normalizeRow({ name: "Kura", city: "Charlotte", "Halal options": "yes", "Takeaway available": "y", tapas: "yes", Upscale: "no" });
  assertEquals([r.halal, r.takeaway, r.small_plates, r.posh], ["yes", "y", "yes", "no"]);
  const rec = buildRecord({
    csv: r,
    details: null,
    possibleDuplicate: "A restaurant with this name is already live in Charlotte",
    ai: null,
    sibling: null,
  });
  assertEquals(rec.amenities.halal, true);
  assertEquals(rec.amenities.takeaway, true);
  assertEquals(rec.amenities.posh, false);
  assertEquals(rec.field_flags.possible_duplicate.status, "needs_check");
  assertEquals(rec.field_flags.cuisine.status, "missing"); // restaurants.cuisine is NOT NULL
});

Deno.test("State: short code for US / Canada / Australia only (matches lib/regions.ts)", () => {
  const comps = (country: string, admin: string) => [
    { longText: "Town", shortText: "Town", types: ["locality"] },
    { longText: "Region", shortText: admin, types: ["administrative_area_level_1"] },
    { longText: country, shortText: "XX", types: ["country"] },
  ];
  const base = { id: "p", displayName: { text: "Kura" }, location: { latitude: 1, longitude: 1 } };
  const us = buildRecord({ csv: normalizeRow({ name: "Kura" }), details: { ...base, addressComponents: comps("United States", "NC") }, ai: null, sibling: null });
  assertEquals(us.state, "NC");
  const uk = buildRecord({ csv: normalizeRow({ name: "Kura" }), details: { ...base, addressComponents: comps("United Kingdom", "England") }, ai: null, sibling: null });
  assertEquals(uk.state, null);
  const csvOnly = buildRecord({ csv: normalizeRow({ name: "Kura", Province: "on" }), details: null, ai: null, sibling: null });
  assertEquals(csvOnly.state, "ON");
});
