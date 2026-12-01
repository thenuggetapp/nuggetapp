import { createClient } from '@supabase/supabase-js';
import { cityAreaOrFilter, isInCityArea } from '@/lib/city-area';

const PAGE_SIZE = 1000; // PostgREST's default max rows per request

function createPublicClient() {
  // Use browser client for public data to avoid server cookie issues in dev
  return createClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!
  );
}

// Every visible restaurant in a city area (city field match, or within the radius),
// fetched in pages so large cities are not silently cut off at 1000 rows.
export async function fetchCityAreaRows<T extends Record<string, any>>(
  city: string,
  columns: string,
  client: any = createPublicClient(),
): Promise<T[]> {
  const orFilter = cityAreaOrFilter(city);
  if (!orFilter) return [];

  const rows: T[] = [];
  for (let from = 0; ; from += PAGE_SIZE) {
    const { data, error } = await client
      .from('restaurants')
      .select(columns)
      .eq('visible', true)
      .or(orFilter)
      .order('id')
      .range(from, from + PAGE_SIZE - 1);

    if (error) throw error;
    rows.push(...((data || []) as T[]));
    if (!data || data.length < PAGE_SIZE) break;
  }

  return rows.filter((row) => isInCityArea(city, row));
}

// Top restaurants for a city page carousel: city field match plus 20 mile radius.
// Street names in addresses are never matched.
export async function getCityAreaRestaurants(
  city: string,
  applyFilters: (query: any) => any = (q) => q,
  limit = 10,
) {
  const orFilter = cityAreaOrFilter(city);
  if (!orFilter) return [];

  let query = createPublicClient()
    .from('restaurants')
    .select('id, name, cuisine, likes_count, address, image_url, google_place_id, city, latitude, longitude')
    .eq('visible', true)
    .or(orFilter);

  query = applyFilters(query);

  // Over-fetch because the bounding box is slightly larger than the radius circle
  const { data, error } = await query
    .order('likes_count', { ascending: false })
    .limit(limit * 5);

  if (error) {
    console.error(`Error fetching ${city} restaurants:`, error);
    return [];
  }

  return (data || [])
    .filter((r: any) => isInCityArea(city, r))
    .slice(0, limit)
    .map(({ city: _city, latitude, longitude, ...restaurant }: any) => restaurant);
}
