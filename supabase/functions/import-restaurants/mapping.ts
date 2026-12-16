// Field definitions and pure helpers. No network calls here, so this file
// is easy to unit-test (see mapping_test.ts).

// ---------------------------------------------------------------------
// Amenity toggles, exactly as they appear on the Amenities tab.
// key -> label. Each key is the SAME as the boolean column name in
// public.restaurants (thenugget-development), so publishing is 1:1.
// ---------------------------------------------------------------------
export const AMENITIES: Record<string, string> = {
  // Family & Kids  ("Nugget Verified" is deliberately NOT here: only a person sets it)
  kids_menu: "Kids Menu",
  high_chairs: "High Chairs Available",
  kids_play_space: "Kids Play Space",
  kids_coloring: "Kids Coloring/Activities",
  kids_potty_toilet: "Kids Potty/Toilet",
  free_kids_meal: "Free Kids Meal",
  one_pound_kids_meal: "£1 Kids Meal",
  games_available: "Games Available",
  teen_favourite: "Teen Favourite",
  // Accessibility
  wheelchair_access: "Wheelchair Access",
  changing_table: "Changing Table",
  baby_change_mens: "Baby Change (Men's)",
  baby_change_womens: "Baby Change (Women's)",
  baby_change_unisex: "Baby Change (Unisex)",
  pram_storage: "Pram Storage",
  // Dining Options
  vegetarian_options: "Vegetarian Options",
  vegan_options: "Vegan Options",
  gluten_free_options: "Gluten-Free Options",
  halal: "Halal Options",
  kosher: "Kosher Options",
  healthy_options: "Healthy Options",
  small_plates: "Small Plates/Tapas",
  // Atmosphere & Services
  outdoor_seating: "Outdoor Seating",
  dog_friendly: "Dog Friendly",
  good_for_groups: "Good for Groups",
  quick_service: "Quick Service",
  takeaway: "Takeaway Available",
  air_conditioning: "Air Conditioning",
  friendly_staff: "Friendly Staff",
  // Vibe
  buzzy: "Buzzy Atmosphere",
  relaxed: "Relaxed",
  posh: "Upscale/Posh",
  fun_quirky: "Fun & Quirky",
  // Location Features
  playground_nearby: "Playground Nearby",
  tourist_attraction_nearby: "Tourist Attraction Nearby",
};

export const BABY_CHANGE_KEYS = [
  "changing_table",
  "baby_change_mens",
  "baby_change_womens",
  "baby_change_unisex",
];

// Required before a record can go live (from the scope of work).
// "baby_change" is satisfied by any of BABY_CHANGE_KEYS.
export const REQUIRED_FAMILY_FIELDS = [
  "high_chairs",
  "kids_menu",
  "baby_change",
  "wheelchair_access",
];

// Fields brand-wide across a chain: copied to a new location as "needs_check".
export const BRAND_LEVEL_FIELDS = ["cuisine", "website_url", "price_level"];
export const BRAND_LEVEL_AMENITIES = [
  "kids_menu",
  "high_chairs",
  "kids_coloring",
  "games_available",
  "free_kids_meal",
  "vegetarian_options",
  "vegan_options",
  "gluten_free_options",
];

// ---------------------------------------------------------------------
// Flags
// ---------------------------------------------------------------------
export type FlagStatus = "verified" | "needs_check" | "missing";
export type Source = "google" | "csv" | "ai" | "copied" | "human";
export interface Flag {
  status: FlagStatus;
  source?: Source;
  note?: string;
}
export type Flags = Record<string, Flag>;

// Who wins when sources disagree. Higher number wins.
// A named person's list beats AI, AI reading the menu beats Google's
// crowd-sourced attributes. Every non-human answer stays "needs_check".
export const SOURCE_PRIORITY: Record<Source, number> = {
  human: 4,
  csv: 3,
  ai: 2,
  copied: 1,
  google: 1,
};

export interface Claim {
  value: boolean;
  source: Source;
  note?: string;
}

/** Pick one answer per amenity from several claims and flag it. */
export function resolveAmenities(
  claims: Record<string, Claim[]>,
): { amenities: Record<string, boolean>; flags: Flags } {
  const amenities: Record<string, boolean> = {};
  const flags: Flags = {};
  for (const [key, list] of Object.entries(claims)) {
    if (!list.length || !(key in AMENITIES)) continue;
    const sorted = [...list].sort(
      (a, b) => SOURCE_PRIORITY[b.source] - SOURCE_PRIORITY[a.source],
    );
    const winner = sorted[0];
    const disagree = list.some((c) => c.value !== winner.value);
    amenities[key] = winner.value;
    const notes = [
      winner.note,
      disagree
        ? `sources disagree: ${list.map((c) => `${c.source}=${c.value ? "yes" : "no"}`).join(", ")}`
        : undefined,
    ].filter(Boolean);
    flags[key] = {
      status: "needs_check",
      source: winner.source,
      ...(notes.length ? { note: notes.join("; ") } : {}),
    };
  }
  return { amenities, flags };
}

/** Mark required family fields that nobody answered as "missing". */
export function addMissingFlags(
  amenities: Record<string, boolean>,
  flags: Flags,
  basics: Record<string, unknown>,
): Flags {
  const out = { ...flags };
  for (const key of REQUIRED_FAMILY_FIELDS) {
    if (key === "baby_change") {
      const answered = BABY_CHANGE_KEYS.filter((k) => k in amenities);
      if (!answered.length) {
        out.baby_change = {
          status: "missing",
          note: "Where is the baby change (men's, women's, unisex)? Call, visit or ask the community.",
        };
      } else {
        out.baby_change = {
          status: "needs_check",
          source: out[answered[0]]?.source,
          note: `answered via ${answered.join(", ")}`,
        };
      }
      continue;
    }
    if (!(key in amenities)) {
      out[key] = { status: "missing", note: "No source found. Call, visit or ask the community." };
    }
  }
  for (const key of ["cuisine", "phone", "website_url", "opening_hours", "address", "latitude"]) {
    const v = basics[key];
    if (v === null || v === undefined || v === "") {
      out[key] = { status: "missing" };
    }
  }
  return out;
}

// ---------------------------------------------------------------------
// CSV helpers
// ---------------------------------------------------------------------

// Different lists use different column names. Map them all to ours.
const HEADER_ALIASES: Record<string, string> = {
  restaurant: "name",
  restaurant_name: "name",
  place: "name",
  place_name: "name",
  title: "name",
  town: "city",
  province: "state",
  state_code: "state",
  state_province: "state",
  street_address: "address",
  full_address: "address",
  location: "address",
  website: "website_url",
  url: "website_url",
  site: "website_url",
  link: "website_url",
  google_maps: "google_maps_url",
  maps: "google_maps_url",
  maps_url: "google_maps_url",
  maps_link: "google_maps_url",
  google_maps_link: "google_maps_url",
  place_id: "google_place_id",
  phone_number: "phone",
  telephone: "phone",
  tel: "phone",
  cuisine_type: "cuisine",
  price: "price_level",
  price_range: "price_level",
  booking: "booking_url",
  booking_reservation_url: "booking_url",
  reservation_url: "booking_url",
  reservations: "booking_url",
  image: "image_url",
  photo: "image_url",
  photo_url: "image_url",
  why_family_friendly: "notes",
  why_its_family_friendly: "notes",
  comments: "notes",
  comment: "notes",
  tips: "notes",
  local_hero_notes: "notes",
  about: "description",
  recommended: "recommended_by",
  submitted_by: "recommended_by",
  // amenity spellings
  kids_menu_available: "kids_menu",
  childrens_menu: "kids_menu",
  high_chair: "high_chairs",
  high_chairs_available: "high_chairs",
  highchairs: "high_chairs",
  play_area: "kids_play_space",
  play_space: "kids_play_space",
  kids_coloring_activities: "kids_coloring",
  kids_colouring: "kids_coloring",
  cheap_kids_meal: "one_pound_kids_meal",
  halal_options: "halal",
  kosher_options: "kosher",
  small_plates_tapas: "small_plates",
  tapas: "small_plates",
  takeaway_available: "takeaway",
  buzzy_atmosphere: "buzzy",
  upscale: "posh",
  upscale_posh: "posh",
  crayons: "kids_coloring",
  coloring: "kids_coloring",
  colouring: "kids_coloring",
  wheelchair: "wheelchair_access",
  wheelchair_accessible: "wheelchair_access",
  accessible: "wheelchair_access",
  baby_change: "changing_table",
  changing_tables: "changing_table",
  stroller_storage: "pram_storage",
  buggy_storage: "pram_storage",
  outdoor: "outdoor_seating",
  patio: "outdoor_seating",
  dogs: "dog_friendly",
  takeout: "takeaway",
  takeaway: "takeaway",
  vegetarian: "vegetarian_options",
  vegan: "vegan_options",
  gluten_free: "gluten_free_options",
  halal: "halal",
  kosher: "kosher",
  playground: "playground_nearby",
};

export function normalizeHeader(h: string): string {
  const k = h
    .replace(/^﻿/, "")
    .trim()
    .toLowerCase()
    .replace(/[’']/g, "")
    .replace(/[^a-z0-9]+/g, "_")
    .replace(/^_+|_+$/g, "");
  return HEADER_ALIASES[k] ?? k;
}

export function normalizeRow(row: Record<string, unknown>): Record<string, string> {
  const out: Record<string, string> = {};
  for (const [k, v] of Object.entries(row)) {
    const key = normalizeHeader(k);
    const val = v === null || v === undefined ? "" : String(v).trim();
    if (!key) continue;
    // If two columns map to the same key, keep the first non-empty one.
    if (out[key] && !val) continue;
    if (out[key] && val && key === "notes") {
      out[key] = `${out[key]} ${val}`;
      continue;
    }
    if (!out[key]) out[key] = val;
  }
  return out;
}

/** yes / y / true / 1 / x / ✓  -> true;  no / n / false / 0 -> false; blank -> null */
export function parseBool(v: string | undefined): boolean | null {
  if (v === undefined) return null;
  const s = v.trim().toLowerCase();
  if (!s) return null;
  if (["yes", "y", "true", "1", "x", "✓", "✔", "available", "yep"].includes(s)) return true;
  if (["no", "n", "false", "0", "none", "not available", "nope"].includes(s)) return false;
  return null;
}

/** "$$", "££", "2", "moderate", "PRICE_LEVEL_MODERATE" -> 2 */
export function parsePriceLevel(v: string | undefined | null): number | null {
  if (!v) return null;
  const s = v.trim().toUpperCase();
  if (!s) return null;
  const symbols = s.match(/^[$£€]+$/);
  if (symbols) return Math.min(4, Math.max(1, s.length));
  const n = Number(s);
  if (Number.isInteger(n) && n >= 1 && n <= 4) return n;
  if (s.includes("INEXPENSIVE") || s === "CHEAP" || s === "BUDGET") return 1;
  if (s.includes("VERY_EXPENSIVE") || s.includes("VERY EXPENSIVE") || s === "LUXURY") return 4;
  if (s.includes("MODERATE")) return 2;
  if (s.includes("EXPENSIVE")) return 3;
  return null;
}

/** Pull a place ID out of a Google Maps link if the link carries one. */
export function placeIdFromMapsUrl(url: string | undefined): string | null {
  if (!url) return null;
  const m =
    url.match(/[?&]query_place_id=([A-Za-z0-9_-]+)/) ??
    url.match(/[?&]q=place_id:([A-Za-z0-9_-]+)/) ??
    url.match(/[?&]place_id=([A-Za-z0-9_-]+)/);
  return m ? m[1] : null;
}

export function cleanUrl(v: string | undefined | null): string | null {
  if (!v) return null;
  const s = v.trim();
  if (!s) return null;
  const withScheme = /^https?:\/\//i.test(s) ? s : `https://${s}`;
  try {
    return new URL(withScheme).toString();
  } catch {
    return null;
  }
}

// ---------------------------------------------------------------------
// Google -> form helpers
// ---------------------------------------------------------------------

/** "mexican_restaurant" -> "Mexican", "pizza_restaurant" -> "Pizza" */
export function cuisineFromTypes(primaryType?: string, types: string[] = []): string | null {
  const generic = new Set(["restaurant", "food", "point_of_interest", "establishment", "meal_takeaway", "meal_delivery"]);
  const candidates = [primaryType, ...types].filter(Boolean) as string[];
  for (const t of candidates) {
    if (generic.has(t)) continue;
    if (t.endsWith("_restaurant") || ["cafe", "bakery", "bar", "pub", "coffee_shop", "ice_cream_shop", "brewery"].includes(t)) {
      const base = t.replace(/_restaurant$/, "").replace(/_/g, " ");
      return base.replace(/\b\w/g, (c) => c.toUpperCase());
    }
  }
  return null;
}

const DAYS = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"];

export interface GooglePeriod {
  open: { day: number; hour?: number; minute?: number };
  close?: { day: number; hour?: number; minute?: number };
}
export type OpeningHours = Record<string, { open: string; close: string }[]>;

const hhmm = (h = 0, m = 0) => `${String(h).padStart(2, "0")}:${String(m).padStart(2, "0")}`;

/** Google regularOpeningHours.periods -> the Opening Hours tab. */
export function hoursFromGoogle(periods: GooglePeriod[] | undefined): OpeningHours | null {
  if (!periods || !periods.length) return null;
  const out: OpeningHours = Object.fromEntries(DAYS.map((d) => [d, []]));
  // Open 24/7 is a single period with no close.
  if (periods.length === 1 && !periods[0].close) {
    for (const d of DAYS) out[d].push({ open: "00:00", close: "23:59" });
    return reorder(out);
  }
  for (const p of periods) {
    const day = DAYS[p.open.day];
    if (!day) continue;
    out[day].push({
      open: hhmm(p.open.hour, p.open.minute),
      // a close time on the next day (e.g. 01:00) is kept as-is; the form shows it as the close time
      close: p.close ? hhmm(p.close.hour, p.close.minute) : "23:59",
    });
  }
  for (const d of DAYS) out[d].sort((a, b) => a.open.localeCompare(b.open));
  return reorder(out);
}

function reorder(h: OpeningHours): OpeningHours {
  const order = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"];
  return Object.fromEntries(order.map((d) => [d, h[d] ?? []]));
}

export interface AddressComponent {
  longText: string;
  shortText: string;
  types: string[];
}

// Countries where the site stores a state/province code (see lib/regions.ts).
export const COUNTRIES_WITH_STATE = ["United States", "Canada", "Australia"];

export function cityCountryFromComponents(
  comps: AddressComponent[] | undefined,
): { city: string | null; country: string | null; state: string | null } {
  if (!comps) return { city: null, country: null, state: null };
  const find = (t: string) => comps.find((c) => c.types.includes(t))?.longText ?? null;
  const country = find("country");
  // Short code like "NC", "ON", "NSW", matching Google's short name, as lib/regions.ts expects.
  const stateCode = comps.find((c) => c.types.includes("administrative_area_level_1"))?.shortText ?? null;
  return {
    city: find("locality") ?? find("postal_town") ?? find("sublocality") ?? find("administrative_area_level_2"),
    country,
    state: country && COUNTRIES_WITH_STATE.includes(country) ? stateCode : null,
  };
}

// ---------------------------------------------------------------------
// Matching helpers
// ---------------------------------------------------------------------

/** Brand name for spotting chains: "Burton's Grill - Blakeney" -> "burtons grill" */
export function brandKey(name: string | null | undefined): string {
  if (!name) return "";
  return name
    .toLowerCase()
    .replace(/[’']/g, "")
    .split(/\s[-–|@(]\s?|\s+at\s+|,/)[0]
    .replace(/[^a-z0-9 ]+/g, " ")
    .replace(/\b(the|restaurant|bar|grill|kitchen|cafe|co)\b/g, " ")
    .replace(/\s+/g, " ")
    .trim();
}

/** Rough 0..1 overlap between two names, used to spot a wrong Google match. */
export function nameSimilarity(a: string, b: string): number {
  const tok = (s: string) =>
    new Set(
      s.toLowerCase().replace(/[’']/g, "").replace(/[^a-z0-9 ]+/g, " ").split(/\s+/).filter((w) => w.length > 1),
    );
  const A = tok(a);
  const B = tok(b);
  if (!A.size || !B.size) return 0;
  let inter = 0;
  for (const w of A) if (B.has(w)) inter++;
  return inter / Math.min(A.size, B.size);
}
