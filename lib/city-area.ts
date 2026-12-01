// "City area" matching: a restaurant belongs to a city if its `city` field matches
// the city name, or if it sits within CITY_AREA_RADIUS_MILES of the city centre.
// This picks up surrounding towns (e.g. Matthews, Belmont) without matching on
// street names (e.g. "Charlotte Rd" in London), because the address text is never used.

export const CITY_AREA_RADIUS_MILES = 20;

export const CITY_AREA_CENTERS: Record<string, { lat: number; lng: number }> = {
  London: { lat: 51.5074, lng: -0.1278 },
  Chicago: { lat: 41.8781, lng: -87.6298 },
  Milwaukee: { lat: 43.0389, lng: -87.9065 },
  Charlotte: { lat: 35.2271, lng: -80.8431 },
  "San Francisco": { lat: 37.7749, lng: -122.4194 },
};

export interface CityAreaCandidate {
  city?: string | null;
  latitude?: number | null;
  longitude?: number | null;
}

export function getCityAreaCenter(cityName: string) {
  const key = Object.keys(CITY_AREA_CENTERS).find(
    (name) => name.toLowerCase() === cityName.trim().toLowerCase(),
  );
  return key ? { name: key, ...CITY_AREA_CENTERS[key] } : null;
}

function distanceMiles(lat1: number, lng1: number, lat2: number, lng2: number) {
  const R = 3958.8;
  const dLat = ((lat2 - lat1) * Math.PI) / 180;
  const dLng = ((lng2 - lng1) * Math.PI) / 180;
  const a =
    Math.sin(dLat / 2) ** 2 +
    Math.cos((lat1 * Math.PI) / 180) *
      Math.cos((lat2 * Math.PI) / 180) *
      Math.sin(dLng / 2) ** 2;
  return R * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
}

// PostgREST `.or()` filter: city name matches, or inside the bounding box of the
// radius. The box is only a cheap pre-filter; isInCityArea() does the exact check.
export function cityAreaOrFilter(cityName: string): string | null {
  const center = getCityAreaCenter(cityName);
  if (!center) return null;
  const latDelta = CITY_AREA_RADIUS_MILES / 69;
  const lngDelta =
    CITY_AREA_RADIUS_MILES / (69 * Math.cos((center.lat * Math.PI) / 180));
  const box = [
    `latitude.gte.${center.lat - latDelta}`,
    `latitude.lte.${center.lat + latDelta}`,
    `longitude.gte.${center.lng - lngDelta}`,
    `longitude.lte.${center.lng + lngDelta}`,
  ].join(",");
  return `city.ilike.%${center.name}%,and(${box})`;
}

export function isInCityArea(
  cityName: string,
  restaurant: CityAreaCandidate,
): boolean {
  const center = getCityAreaCenter(cityName);
  if (!center) return false;

  if (restaurant.city?.toLowerCase().includes(center.name.toLowerCase())) {
    return true;
  }
  if (restaurant.latitude == null || restaurant.longitude == null) return false;
  return (
    distanceMiles(
      center.lat,
      center.lng,
      restaurant.latitude,
      restaurant.longitude,
    ) <= CITY_AREA_RADIUS_MILES
  );
}
