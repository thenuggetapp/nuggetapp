// Turns (CSV row + Google details + AI result + sibling location) into one
// record for restaurant_imports. Pure function, no network: easy to test.

import type { AiResult } from "./ai.ts";
import { googleAmenityClaims, type PlaceDetails } from "./google.ts";
import {
  addMissingFlags,
  AMENITIES,
  BRAND_LEVEL_AMENITIES,
  BRAND_LEVEL_FIELDS,
  type Claim,
  cityCountryFromComponents,
  cleanUrl,
  cuisineFromTypes,
  type Flags,
  hoursFromGoogle,
  nameSimilarity,
  parseBool,
  parsePriceLevel,
  resolveAmenities,
} from "./mapping.ts";

// Google's core listing data (name, address, coordinates, phone, website,
// hours, price) is the "Auto" tier in the scope of work. We trust it as
// verified. Change to "needs_check" if you want a person to eyeball it too.
const GOOGLE_CORE_STATUS: "verified" | "needs_check" = "verified";

export interface SiblingLocation {
  id: string;
  name: string | null;
  cuisine: string | null;
  website_url: string | null;
  price_level: number | null;
  amenities: Record<string, boolean>;
}

export interface BuildInput {
  csv: Record<string, string>;
  details: PlaceDetails | null;
  matchNote?: string;
  /** A live restaurant with the same name in the same city (could be a chain's other branch). */
  possibleDuplicate?: string;
  ai: AiResult | null;
  sibling: SiblingLocation | null;
}

export interface BuiltRecord {
  name: string | null;
  cuisine: string | null;
  description: string | null;
  phone: string | null;
  price_level: number | null;
  website_url: string | null;
  google_maps_url: string | null;
  booking_url: string | null;
  image_url: string | null;
  address: string | null;
  city: string | null;
  state: string | null;
  country: string | null;
  latitude: number | null;
  longitude: number | null;
  google_place_id: string | null;
  business_status: string | null;
  opening_hours: ReturnType<typeof hoursFromGoogle>;
  amenities: Record<string, boolean>;
  field_flags: Flags;
  recommended_by: string | null;
  source: string | null;
}

export function buildRecord({ csv, details: d, matchNote, possibleDuplicate, ai, sibling }: BuildInput): BuiltRecord {
  const flags: Flags = {};
  const g = GOOGLE_CORE_STATUS;

  // Prefer Google for the "Auto" fields, fall back to whatever the list had.
  const pick = <T>(field: string, fromGoogle: T | null | undefined, fromCsv: T | null | undefined): T | null => {
    if (fromGoogle !== null && fromGoogle !== undefined && fromGoogle !== "") {
      flags[field] = { status: g, source: "google" };
      return fromGoogle;
    }
    if (fromCsv !== null && fromCsv !== undefined && fromCsv !== "") {
      flags[field] = { status: "needs_check", source: "csv" };
      return fromCsv;
    }
    return null;
  };

  const { city: gCity, country: gCountry, state: gState } = cityCountryFromComponents(d?.addressComponents);

  const name = pick("name", d?.displayName?.text, csv.name || null);
  const address = pick("address", d?.formattedAddress, csv.address || null);
  const city = pick("city", gCity, csv.city || null);
  const country = pick("country", gCountry, csv.country || null);
  const state = pick("state", gState, csv.state ? csv.state.toUpperCase() : null);
  const phone = pick("phone", d?.internationalPhoneNumber ?? d?.nationalPhoneNumber, csv.phone || null);
  const website_url = pick("website_url", cleanUrl(d?.websiteUri), cleanUrl(csv.website_url));
  const google_maps_url = d?.googleMapsUri ?? cleanUrl(csv.google_maps_url);
  const price_level = pick("price_level", parsePriceLevel(d?.priceLevel), parsePriceLevel(csv.price_level));
  const opening_hours = pick("opening_hours", hoursFromGoogle(d?.regularOpeningHours?.periods), null);

  let latitude: number | null = null;
  let longitude: number | null = null;
  if (d?.location) {
    latitude = d.location.latitude;
    longitude = d.location.longitude;
    flags.latitude = { status: g, source: "google" };
    flags.longitude = { status: g, source: "google" };
  } else {
    const lat = Number(csv.latitude);
    const lng = Number(csv.longitude);
    if (csv.latitude && csv.longitude && Number.isFinite(lat) && Number.isFinite(lng) && (lat !== 0 || lng !== 0)) {
      latitude = lat;
      longitude = lng;
      flags.latitude = { status: "needs_check", source: "csv" };
      flags.longitude = { status: "needs_check", source: "csv" };
    }
  }

  // Cuisine: the list wins if it says one, otherwise Google's place type.
  let cuisine: string | null = null;
  if (csv.cuisine) {
    cuisine = csv.cuisine;
    flags.cuisine = { status: "needs_check", source: "csv" };
  } else {
    const c = cuisineFromTypes(d?.primaryType, d?.types);
    if (c) {
      cuisine = c;
      flags.cuisine = { status: "needs_check", source: "google", note: "from Google place type" };
    }
  }

  const booking_url = cleanUrl(csv.booking_url);
  if (booking_url) flags.booking_url = { status: "needs_check", source: "csv" };
  const image_url = cleanUrl(csv.image_url);
  if (image_url) flags.image_url = { status: "needs_check", source: "csv" };

  // Was Google's match clearly the same place the list meant?
  if (d && csv.name && d.displayName?.text) {
    const sim = nameSimilarity(csv.name, d.displayName.text);
    if (sim < 0.5) {
      flags.google_match = {
        status: "needs_check",
        source: "google",
        note: `List says "${csv.name}", Google matched "${d.displayName.text}". Confirm it's the same place.`,
      };
    }
  }
  if (matchNote) flags.google_match = { status: "needs_check", source: "google", note: matchNote };
  if (possibleDuplicate) {
    flags.possible_duplicate = { status: "needs_check", note: possibleDuplicate };
  }
  if (!d) {
    flags.google_match = {
      status: "missing",
      note: "No Google match. Add the address or a Google Maps link to the row and re-import, or fill Location by hand.",
    };
  }

  // ---- Amenities: gather every claim, then pick one answer per toggle
  const claims: Record<string, Claim[]> = {};
  const add = (k: string, c: Claim) => (claims[k] ??= []).push(c);

  if (d) {
    for (const [k, v] of Object.entries(googleAmenityClaims(d))) add(k, { value: v, source: "google" });
  }
  for (const k of Object.keys(AMENITIES)) {
    const v = parseBool(csv[k]);
    if (v !== null) {
      add(k, {
        value: v,
        source: "csv",
        note: csv.recommended_by ? `per ${csv.recommended_by}` : undefined,
      });
    }
  }
  for (const [k, v] of Object.entries(ai?.amenities ?? {})) {
    add(k, { value: v.value, source: "ai", note: v.evidence ? `"${v.evidence}"` : undefined });
  }
  if (sibling) {
    for (const k of BRAND_LEVEL_AMENITIES) {
      if (k in sibling.amenities && !claims[k]) {
        add(k, {
          value: sibling.amenities[k],
          source: "copied",
          note: `copied from other location (${sibling.name ?? sibling.id}); confirm for this site`,
        });
      }
    }
  }

  const { amenities, flags: amenityFlags } = resolveAmenities(claims);
  Object.assign(flags, amenityFlags);

  // ---- Chain: brand-level basics copied from a sibling location
  let finalCuisine = cuisine;
  let finalWebsite = website_url;
  let finalPrice = price_level;
  if (sibling) {
    const note = `copied from other location (${sibling.name ?? sibling.id}); confirm for this site`;
    for (const f of BRAND_LEVEL_FIELDS) {
      if (f === "cuisine" && !finalCuisine && sibling.cuisine) {
        finalCuisine = sibling.cuisine;
        flags.cuisine = { status: "needs_check", source: "copied", note };
      }
      if (f === "website_url" && !finalWebsite && sibling.website_url) {
        finalWebsite = sibling.website_url;
        flags.website_url = { status: "needs_check", source: "copied", note };
      }
      if (f === "price_level" && !finalPrice && sibling.price_level) {
        finalPrice = sibling.price_level;
        flags.price_level = { status: "needs_check", source: "copied", note };
      }
    }
  }

  // ---- Description: list's own text > AI write-up of the notes > raw notes
  let description: string | null = null;
  if (csv.description) {
    description = csv.description;
    flags.description = { status: "needs_check", source: "csv" };
  } else if (ai?.description) {
    description = ai.description;
    flags.description = { status: "needs_check", source: "ai", note: "written by AI from the notes" };
  } else if (csv.notes) {
    description = csv.notes;
    flags.description = { status: "needs_check", source: "csv", note: "raw notes from the list; tidy up" };
  }

  const finalFlags = addMissingFlags(amenities, flags, {
    cuisine: finalCuisine,
    phone,
    website_url: finalWebsite,
    opening_hours,
    address,
    latitude,
  });

  return {
    name,
    cuisine: finalCuisine,
    description,
    phone,
    price_level: finalPrice,
    website_url: finalWebsite,
    google_maps_url,
    booking_url,
    image_url,
    address,
    city,
    state,
    country,
    latitude,
    longitude,
    google_place_id: d?.id ?? null,
    business_status: d?.businessStatus ?? null,
    opening_hours,
    amenities,
    field_flags: finalFlags,
    recommended_by: csv.recommended_by || null,
    source: csv.source || null,
  };
}
