import { Header } from '@/components/Header';
import { generateWebsiteStructuredData } from '@/lib/website-structured-data';
import { SearchSection } from '@/components/home/SearchSection';
import { RestaurantCarousel } from '@/components/home/RestaurantCarousel';
import { PopularFilters } from '@/components/home/PopularFilters';
import { createClient as createBrowserClient } from '@supabase/supabase-js';
import { getCityAreaFilterCounts } from '@/lib/filter-counts';
import { cityAreaOrFilter, isInCityArea } from '@/lib/city-area';

export const dynamic = 'force-dynamic';
export const revalidate = 0;

interface Restaurant {
  id: string;
  name: string;
  cuisine: string;
  likes_count: number;
  address: string;
  image_url: string | null;
  google_place_id?: string | null;
}

const CITY = 'Charlotte';

// Restaurants whose city field is Charlotte, plus anything within 20 miles of the
// city centre (surrounding towns). Street names in addresses are never matched.
async function getCityRestaurants(
  applyFilters: (query: any) => any,
): Promise<Restaurant[]> {
  // Use browser client for public data to avoid server cookie issues in dev
  const supabase = createBrowserClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!
  );

  let query = supabase
    .from('restaurants')
    .select('id, slug, name, cuisine, likes_count, address, image_url, google_place_id, city, latitude, longitude')
    .eq('visible', true)
    .or(cityAreaOrFilter(CITY)!);

  query = applyFilters(query);

  // Over-fetch because the bounding box is slightly larger than the 20 mile circle
  const { data, error } = await query
    .order('likes_count', { ascending: false })
    .limit(50);

  if (error) {
    console.error('Error fetching Charlotte restaurants:', error);
    return [];
  }

  return (data || [])
    .filter((r: any) => isInCityArea(CITY, r))
    .slice(0, 10)
    .map(({ city, latitude, longitude, ...restaurant }: any) => restaurant);
}

const getFeaturedRestaurants = () =>
  getCityRestaurants((q) => q.eq('high_chairs', true));

const getDogFriendlyRestaurants = () =>
  getCityRestaurants((q) => q.eq('dog_friendly', true));

const getBabyChangeRestaurants = () =>
  getCityRestaurants((q) =>
    q.or('baby_change_mens.eq.true,baby_change_womens.eq.true,baby_change_unisex.eq.true')
  );

const getKidsColouringRestaurants = () =>
  getCityRestaurants((q) => q.eq('kids_colouring', true));

export default async function Charlotte() {
  const websiteStructuredData = generateWebsiteStructuredData();

  // Fetch data on the server
  const [
    featuredRestaurants,
    dogFriendlyRestaurants,
    babyChangeRestaurants,
    kidsColouringRestaurants,
    filterCounts
  ] = await Promise.all([
    getFeaturedRestaurants(),
    getDogFriendlyRestaurants(),
    getBabyChangeRestaurants(),
    getKidsColouringRestaurants(),
    getCityAreaFilterCounts(CITY)
  ]);

  return (
    <>
      <script
        type="application/ld+json"
        dangerouslySetInnerHTML={{ __html: JSON.stringify(websiteStructuredData) }}
      />
      <div className="min-h-screen">
        <div className="relative min-h-[500px] md:min-h-[600px] md:m-10 md:rounded-t-xl">
          <div className="absolute inset-0 z-0 md:rounded-t-xl md:overflow-hidden">
            <img
              src="/charlotte-hero-01.jpg"
              alt="Charlotte skyline at sunset"
              className="w-full h-full object-cover object-center"
            />
            <div className="absolute inset-0 bg-gradient-to-t from-black/80 via-black/40 to-black/20" />
          </div>

          <div className="relative z-10">
            <Header />
          </div>

          <div className="relative z-20 container mx-auto px-4 pt-8 md:pt-16 pb-16 md:pb-24">
            <div className="max-w-4xl mx-auto text-center">
              <div className="space-y-4 mt-[120px] md:mt-24">
                <h1 className="text-[2.8125rem] sm:text-4xl md:text-5xl lg:text-6xl font-extralight text-white tracking-tight font-serif drop-shadow-lg leading-[1] sm:leading-tight">
                  Search for family friendly restaurants in Charlotte
                </h1>
              </div>

              <SearchSection defaultCity="Charlotte" />
            </div>
          </div>
        </div>

        <main>
          <PopularFilters location="Charlotte" filterCounts={filterCounts} />

          <RestaurantCarousel
            restaurants={featuredRestaurants}
            title="Charlotte restaurants with high chairs"
            titleLink="/search?q=Charlotte&high_chairs=true"
          />

          <RestaurantCarousel
            restaurants={dogFriendlyRestaurants}
            title="Charlotte restaurants that are dog friendly"
            titleLink="/search?q=Charlotte&dog_friendly=true"
          />

          <RestaurantCarousel
            restaurants={babyChangeRestaurants}
            title="Charlotte restaurants with baby change"
            titleLink="/search?q=Charlotte&baby_change=true"
          />

          <RestaurantCarousel
            restaurants={kidsColouringRestaurants}
            title="Charlotte restaurants with kids colouring"
            titleLink="/search?q=Charlotte&kids_colouring=true"
          />
        </main>
    </div>
    </>
  );
}
