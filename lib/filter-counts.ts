import { createClient as createBrowserClient } from '@supabase/supabase-js';
import { cityAreaOrFilter, isInCityArea } from '@/lib/city-area';

const AMENITY_FILTERS = [
  'high_chairs',
  'baby_change_unisex',
  'kids_potty_toilet',
  'kids_colouring',
  'kids_play_space',
  'playground_nearby',
  'kids_menu',
  'free_kids_meal',
  'pram_storage',
  'games_available',
  'outdoor',
  'wheelchair',
  'dog_friendly',
  'quick_service',
];

export async function getFilterCounts(city: string): Promise<Record<string, number>> {
  const supabase = createBrowserClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!
  );

  const counts: Record<string, number> = {};

  await Promise.all(
    AMENITY_FILTERS.map(async (filter) => {
      const { count, error } = await supabase
        .from('restaurants')
        .select('id', { count: 'exact', head: true })
        .eq('visible', true)
        .eq(filter, true)
        .ilike('address', `%${city}%`);

      if (!error) {
        counts[filter] = count || 0;
      } else {
        counts[filter] = 0;
      }
    })
  );

  return counts;
}

// Amenity counts for a city area: city field match plus everything within the
// city's radius (see lib/city-area.ts). Counted in memory because the radius check
// needs coordinates.
export async function getCityAreaFilterCounts(city: string): Promise<Record<string, number>> {
  const counts: Record<string, number> = Object.fromEntries(
    AMENITY_FILTERS.map((filter) => [filter, 0]),
  );

  const orFilter = cityAreaOrFilter(city);
  if (!orFilter) return counts;

  const supabase = createBrowserClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!
  );

  const { data, error } = await supabase
    .from('restaurants')
    .select(`id, city, latitude, longitude, ${AMENITY_FILTERS.join(', ')}`)
    .eq('visible', true)
    .or(orFilter);

  if (error) {
    console.error('Error fetching city area filter counts:', error);
    return counts;
  }

  for (const restaurant of (data || []) as any[]) {
    if (!isInCityArea(city, restaurant)) continue;
    for (const filter of AMENITY_FILTERS) {
      if (restaurant[filter] === true) counts[filter] += 1;
    }
  }

  return counts;
}
