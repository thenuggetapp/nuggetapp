create table public.restaurants (
  id uuid not null default gen_random_uuid (),
  name text not null,
  slug text not null,
  cuisine text not null,
  rating numeric(3, 2) null default 0,
  review_count integer null default 0,
  price_level integer null,
  address text not null,
  latitude numeric(10, 8) not null,
  longitude numeric(11, 8) not null,
  image_url text null,
  nugget_verified boolean null default false,
  kids_menu boolean null default false,
  high_chairs boolean null default false,
  changing_table boolean null default false,
  created_at timestamp with time zone null default now(),
  updated_at timestamp with time zone null default now(),
  opening_times jsonb null default '{}'::jsonb,
  city text null,
  country text null,
  google_maps_url text null,
  website_url text null,
  wheelchair_access boolean null default false,
  outdoor_seating boolean null default false,
  playground_nearby boolean null default false,
  kids_coloring boolean null default false,
  games_available boolean null default false,
  kids_play_space boolean null default false,
  kids_potty_toilet boolean null default false,
  teen_favourite boolean null default false,
  free_kids_meal boolean null default false,
  one_pound_kids_meal boolean null default false,
  baby_change_womens boolean null default false,
  baby_change_mens boolean null default false,
  baby_change_unisex boolean null default false,
  pram_storage boolean null default false,
  air_conditioning boolean null default false,
  dog_friendly boolean null default false,
  vegetarian_options boolean null default false,
  vegan_options boolean null default false,
  gluten_free_options boolean null default false,
  halal boolean null default false,
  kosher boolean null default false,
  healthy_options boolean null default false,
  small_plates boolean null default false,
  takeaway boolean null default false,
  quick_service boolean null default false,
  good_for_groups boolean null default false,
  fun_quirky boolean null default false,
  relaxed boolean null default false,
  buzzy boolean null default false,
  posh boolean null default false,
  friendly_staff boolean null default false,
  tourist_attraction_nearby boolean null default false,
  visible boolean null default true,
  phone text null,
  description text null,
  likes_count integer null default 0,
  booking_url text null,
  google_place_id text null,
  added_by_user_id uuid null,
  owner_verified boolean not null default false,
  constraint restaurants_pkey primary key (id),
  constraint restaurants_slug_key unique (slug),
  constraint restaurants_added_by_user_id_fkey foreign KEY (added_by_user_id) references user_profiles (id) on delete set null,
  constraint restaurants_price_level_check check (
    (
      (price_level >= 1)
      and (price_level <= 4)
    )
  )
)
with
  (parallel_workers = 4, fillfactor = 90) TABLESPACE pg_default;

create index IF not exists idx_restaurants_added_by_user_id on public.restaurants using btree (added_by_user_id) TABLESPACE pg_default;

create index IF not exists idx_restaurants_amenities on public.restaurants using btree (outdoor_seating, wheelchair_access) TABLESPACE pg_default
where
  (visible = true);

create index IF not exists idx_restaurants_city on public.restaurants using btree (city) TABLESPACE pg_default;

create index IF not exists idx_restaurants_city_covering on public.restaurants using btree (city, rating desc) INCLUDE (
  id,
  name,
  slug,
  cuisine,
  address,
  image_url,
  latitude,
  longitude
) TABLESPACE pg_default
where
  (visible = true);

create index IF not exists idx_restaurants_city_cuisine_rating on public.restaurants using btree (city, cuisine, rating desc) TABLESPACE pg_default
where
  (visible = true);

create index IF not exists idx_restaurants_city_name_visible on public.restaurants using btree (city, name) TABLESPACE pg_default
where
  (visible = true);

create index IF not exists idx_restaurants_city_visible on public.restaurants using btree (city, visible) TABLESPACE pg_default
where
  (visible = true);

create index IF not exists idx_restaurants_city_visible_rating on public.restaurants using btree (city, visible, rating desc) TABLESPACE pg_default
where
  (visible = true);

create index IF not exists idx_restaurants_country on public.restaurants using btree (country) TABLESPACE pg_default;

create index IF not exists idx_restaurants_cuisine on public.restaurants using btree (cuisine) TABLESPACE pg_default;

create index IF not exists idx_restaurants_cuisine_covering on public.restaurants using btree (cuisine, rating desc) INCLUDE (id, name, slug, city, address, image_url) TABLESPACE pg_default
where
  (visible = true);

create index IF not exists idx_restaurants_cuisine_rating on public.restaurants using btree (cuisine, rating desc nulls last) TABLESPACE pg_default
where
  (visible = true);

create index IF not exists idx_restaurants_cuisine_trgm on public.restaurants using gin (lower(cuisine) gin_trgm_ops) TABLESPACE pg_default;

create index IF not exists idx_restaurants_google_place_id on public.restaurants using btree (google_place_id) TABLESPACE pg_default
where
  (google_place_id is not null);

create index IF not exists idx_restaurants_id_desc on public.restaurants using btree (id desc) TABLESPACE pg_default;

create index IF not exists idx_restaurants_list_covering on public.restaurants using btree (visible, city, cuisine, rating desc) INCLUDE (
  id,
  name,
  slug,
  address,
  latitude,
  longitude,
  image_url
) TABLESPACE pg_default
where
  (visible = true);

create index IF not exists idx_restaurants_location on public.restaurants using btree (latitude, longitude) TABLESPACE pg_default;

create index IF not exists idx_restaurants_name_trgm on public.restaurants using gin (lower(name) gin_trgm_ops) TABLESPACE pg_default
where
  (visible = true);

create index IF not exists idx_restaurants_rating on public.restaurants using btree (rating desc) TABLESPACE pg_default;

create index IF not exists idx_restaurants_rating_name on public.restaurants using btree (rating desc nulls last, name) TABLESPACE pg_default;

create index IF not exists idx_restaurants_search_fts on public.restaurants using gin (
  to_tsvector(
    'english'::regconfig,
    (
      (
        (
          (COALESCE(name, ''::text) || ' '::text) || COALESCE(description, ''::text)
        ) || ' '::text
      ) || COALESCE(cuisine, ''::text)
    )
  )
) TABLESPACE pg_default
where
  (visible = true);

create index IF not exists idx_restaurants_slug on public.restaurants using btree (slug) TABLESPACE pg_default;

create index IF not exists idx_restaurants_visible on public.restaurants using btree (visible) TABLESPACE pg_default;

create index IF not exists idx_restaurants_visible_rating_id on public.restaurants using btree (visible, rating desc, id) TABLESPACE pg_default
where
  (visible = true);

create index IF not exists restaurants_likes_count_idx on public.restaurants using btree (likes_count) TABLESPACE pg_default;

create index IF not exists restaurants_name_idx on public.restaurants using btree (name) TABLESPACE pg_default;

create trigger audit_restaurants
after INSERT
or DELETE
or
update on restaurants for EACH row
execute FUNCTION audit_restaurant_changes ();