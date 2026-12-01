import { Header } from '@/components/Header';
import { generateWebsiteStructuredData } from '@/lib/website-structured-data';
import { SearchSection } from '@/components/home/SearchSection';
import { RestaurantCarousel } from '@/components/home/RestaurantCarousel';
import { PopularFilters } from '@/components/home/PopularFilters';
import { getCityAreaFilterCounts } from '@/lib/filter-counts';
import { getCityAreaRestaurants } from '@/lib/city-area-queries';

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

const CITY = 'Milwaukee';

const getFeaturedRestaurants = () =>
  getCityAreaRestaurants(CITY, (q) => q.eq('high_chairs', true));

const getDogFriendlyRestaurants = () =>
  getCityAreaRestaurants(CITY, (q) => q.eq('dog_friendly', true));

const getBabyChangeRestaurants = () =>
  getCityAreaRestaurants(CITY, (q) =>
    q.or('baby_change_mens.eq.true,baby_change_womens.eq.true,baby_change_unisex.eq.true')
  );

const getKidsColouringRestaurants = () =>
  getCityAreaRestaurants(CITY, (q) => q.eq('kids_colouring', true));

export default async function Milwaukee() {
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
              src="/milwaukee-hero-01.jpg"
              alt="Milwaukee skyline along Lake Michigan"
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
                  Search for family friendly restaurants in Milwaukee
                </h1>
              </div>

              <SearchSection defaultCity="Milwaukee" />
            </div>
          </div>
        </div>

        <main>
          <PopularFilters location="Milwaukee" filterCounts={filterCounts} />

          <RestaurantCarousel
            restaurants={featuredRestaurants}
            title="Milwaukee restaurants with high chairs"
            titleLink="/search?q=Milwaukee&high_chairs=true"
          />

          <RestaurantCarousel
            restaurants={dogFriendlyRestaurants}
            title="Milwaukee restaurants that are dog friendly"
            titleLink="/search?q=Milwaukee&dog_friendly=true"
          />

          <RestaurantCarousel
            restaurants={babyChangeRestaurants}
            title="Milwaukee restaurants with baby change"
            titleLink="/search?q=Milwaukee&baby_change=true"
          />

          <RestaurantCarousel
            restaurants={kidsColouringRestaurants}
            title="Milwaukee restaurants with kids colouring"
            titleLink="/search?q=Milwaukee&kids_colouring=true"
          />
        </main>
    </div>
    </>
  );
}
