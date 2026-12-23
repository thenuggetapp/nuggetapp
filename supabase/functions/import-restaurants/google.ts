// Google Places API (New). Docs: https://developers.google.com/maps/documentation/places/web-service/op-overview
// Uses the project's existing GOOGLE_PLACES_API_KEY secret (the same one the
// google-places function uses). The key needs "Places API (New)" enabled.

import type { AddressComponent, GooglePeriod } from "./mapping.ts";

const BASE = "https://places.googleapis.com/v1";

export interface PlaceDetails {
  id: string;
  displayName?: { text: string };
  formattedAddress?: string;
  addressComponents?: AddressComponent[];
  location?: { latitude: number; longitude: number };
  nationalPhoneNumber?: string;
  internationalPhoneNumber?: string;
  websiteUri?: string;
  googleMapsUri?: string;
  regularOpeningHours?: { periods?: GooglePeriod[] };
  priceLevel?: string;
  primaryType?: string;
  types?: string[];
  businessStatus?: string;
  // Atmosphere attributes (billed at a higher SKU, but they fill several toggles)
  menuForChildren?: boolean;
  goodForChildren?: boolean;
  outdoorSeating?: boolean;
  allowsDogs?: boolean;
  goodForGroups?: boolean;
  takeout?: boolean;
  servesVegetarianFood?: boolean;
  accessibilityOptions?: {
    wheelchairAccessibleEntrance?: boolean;
    wheelchairAccessibleRestroom?: boolean;
    wheelchairAccessibleSeating?: boolean;
  };
}

const DETAIL_FIELDS = [
  "id",
  "displayName",
  "formattedAddress",
  "addressComponents",
  "location",
  "nationalPhoneNumber",
  "internationalPhoneNumber",
  "websiteUri",
  "googleMapsUri",
  "regularOpeningHours",
  "priceLevel",
  "primaryType",
  "types",
  "businessStatus",
  "menuForChildren",
  "goodForChildren",
  "outdoorSeating",
  "allowsDogs",
  "goodForGroups",
  "takeout",
  "servesVegetarianFood",
  "accessibilityOptions",
].join(",");

function key(): string {
  const k = Deno.env.get("GOOGLE_PLACES_API_KEY") ?? Deno.env.get("GOOGLE_MAPS_API_KEY");
  if (!k) throw new Error("GOOGLE_PLACES_API_KEY is not set");
  return k;
}

async function call<T>(url: string, init: RequestInit, fieldMask: string, tries = 3): Promise<T> {
  for (let attempt = 1; ; attempt++) {
    const res = await fetch(url, {
      ...init,
      headers: {
        "Content-Type": "application/json",
        "X-Goog-Api-Key": key(),
        "X-Goog-FieldMask": fieldMask,
        ...(init.headers ?? {}),
      },
      signal: AbortSignal.timeout(15_000),
    });
    if (res.ok) return (await res.json()) as T;
    if ((res.status === 429 || res.status >= 500) && attempt < tries) {
      await new Promise((r) => setTimeout(r, 1000 * attempt));
      continue;
    }
    throw new Error(`Google Places ${res.status}: ${(await res.text()).slice(0, 300)}`);
  }
}

/** Find the best-matching place for "name, address, city". */
export async function searchPlace(
  query: string,
): Promise<{ id: string; name: string; address: string } | null> {
  const data = await call<{ places?: { id: string; displayName?: { text: string }; formattedAddress?: string }[] }>(
    `${BASE}/places:searchText`,
    { method: "POST", body: JSON.stringify({ textQuery: query, pageSize: 3 }) },
    "places.id,places.displayName,places.formattedAddress",
  );
  const p = data.places?.[0];
  if (!p) return null;
  return { id: p.id, name: p.displayName?.text ?? "", address: p.formattedAddress ?? "" };
}

export function getPlaceDetails(placeId: string): Promise<PlaceDetails> {
  return call<PlaceDetails>(`${BASE}/places/${encodeURIComponent(placeId)}`, { method: "GET" }, DETAIL_FIELDS);
}

/** Google's yes/no attributes mapped onto our amenity toggles. */
export function googleAmenityClaims(d: PlaceDetails): Record<string, boolean> {
  const out: Record<string, boolean> = {};
  const set = (k: string, v: boolean | undefined) => {
    if (typeof v === "boolean") out[k] = v;
  };
  set("kids_menu", d.menuForChildren);
  set("outdoor_seating", d.outdoorSeating);
  set("dog_friendly", d.allowsDogs);
  set("good_for_groups", d.goodForGroups);
  set("takeaway", d.takeout);
  set("vegetarian_options", d.servesVegetarianFood);
  set("wheelchair_access", d.accessibilityOptions?.wheelchairAccessibleEntrance);
  return out;
}
