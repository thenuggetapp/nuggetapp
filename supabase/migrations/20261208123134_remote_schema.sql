


SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;


CREATE EXTENSION IF NOT EXISTS "pg_net" WITH SCHEMA "extensions";






COMMENT ON SCHEMA "public" IS 'standard public schema';



CREATE EXTENSION IF NOT EXISTS "cube" WITH SCHEMA "public";






CREATE EXTENSION IF NOT EXISTS "earthdistance" WITH SCHEMA "public";






CREATE EXTENSION IF NOT EXISTS "hypopg" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "index_advisor" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "pg_stat_statements" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "pg_trgm" WITH SCHEMA "public";






CREATE EXTENSION IF NOT EXISTS "pgcrypto" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "supabase_vault" WITH SCHEMA "vault";






CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA "extensions";






CREATE TYPE "public"."stripe_order_status" AS ENUM (
    'pending',
    'completed',
    'canceled'
);


ALTER TYPE "public"."stripe_order_status" OWNER TO "postgres";


CREATE TYPE "public"."stripe_subscription_status" AS ENUM (
    'not_started',
    'incomplete',
    'incomplete_expired',
    'trialing',
    'active',
    'past_due',
    'canceled',
    'unpaid',
    'paused'
);


ALTER TYPE "public"."stripe_subscription_status" OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."admin_sync_all_roles_to_jwt"() RETURNS TABLE("synced_count" bigint)
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
DECLARE
  user_record RECORD;
  sync_count bigint := 0;
BEGIN
  -- Check if caller is admin
  IF (auth.jwt() -> 'app_metadata' ->> 'role') != 'admin' THEN
    RAISE EXCEPTION 'Only admins can sync roles to JWT';
  END IF;
  
  -- Sync all users
  FOR user_record IN 
    SELECT up.id, up.role 
    FROM user_profiles up
    WHERE up.role IS NOT NULL
  LOOP
    UPDATE auth.users
    SET raw_app_meta_data = 
      COALESCE(raw_app_meta_data, '{}'::jsonb) || 
      jsonb_build_object('role', user_record.role)
    WHERE id = user_record.id;
    
    sync_count := sync_count + 1;
  END LOOP;
  
  RETURN QUERY SELECT sync_count;
END;
$$;


ALTER FUNCTION "public"."admin_sync_all_roles_to_jwt"() OWNER TO "postgres";


COMMENT ON FUNCTION "public"."admin_sync_all_roles_to_jwt"() IS 'Admin function to sync all existing user roles to their JWT tokens. Returns number of users synced.';



CREATE OR REPLACE FUNCTION "public"."admin_update_user_role"("target_user_id" "uuid", "new_role" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
BEGIN
  -- Validate role
  IF new_role NOT IN ('customer', 'owner', 'admin', 'local_hero') THEN
    RAISE EXCEPTION 'Invalid role: %', new_role;
  END IF;
  
  -- Check if caller is admin (using JWT to avoid circular dependency)
  IF (auth.jwt() -> 'app_metadata' ->> 'role') != 'admin' THEN
    RAISE EXCEPTION 'Only admins can update user roles';
  END IF;
  
  -- Update user_profiles table
  UPDATE user_profiles
  SET 
    role = new_role,
    updated_at = now()
  WHERE id = target_user_id;
  
  -- Update auth.users app_metadata (for JWT)
  -- This is SAFE here because we're not in a trigger
  UPDATE auth.users
  SET raw_app_meta_data = 
    COALESCE(raw_app_meta_data, '{}'::jsonb) || 
    jsonb_build_object('role', new_role)
  WHERE id = target_user_id;
  
  -- Note: User needs to sign out and back in to get updated JWT
END;
$$;


ALTER FUNCTION "public"."admin_update_user_role"("target_user_id" "uuid", "new_role" "text") OWNER TO "postgres";


COMMENT ON FUNCTION "public"."admin_update_user_role"("target_user_id" "uuid", "new_role" "text") IS 'Admin function to update user role in both user_profiles and auth.users JWT metadata. User must sign out/in to see changes.';



CREATE OR REPLACE FUNCTION "public"."audit_restaurant_changes"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
BEGIN
IF TG_OP = 'DELETE' THEN
INSERT INTO audit_logs (user_id, action, table_name, record_id, old_data)
VALUES (auth.uid(), 'DELETE', 'restaurants', OLD.id, to_jsonb(OLD));
RETURN OLD;
ELSIF TG_OP = 'UPDATE' THEN
INSERT INTO audit_logs (user_id, action, table_name, record_id, old_data, new_data)
VALUES (auth.uid(), 'UPDATE', 'restaurants', NEW.id, to_jsonb(OLD), to_jsonb(NEW));
RETURN NEW;
ELSIF TG_OP = 'INSERT' THEN
INSERT INTO audit_logs (user_id, action, table_name, record_id, new_data)
VALUES (auth.uid(), 'INSERT', 'restaurants', NEW.id, to_jsonb(NEW));
RETURN NEW;
END IF;
RETURN NULL;
END;
$$;


ALTER FUNCTION "public"."audit_restaurant_changes"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."calculate_distance"("lat1" numeric, "lng1" numeric, "lat2" numeric, "lng2" numeric) RETURNS numeric
    LANGUAGE "plpgsql" IMMUTABLE
    AS $$
DECLARE
r decimal := 6371;
dlat decimal;
dlng decimal;
a decimal;
c decimal;
BEGIN
dlat := radians(lat2 - lat1);
dlng := radians(lng2 - lng1);
a := sin(dlat/2) * sin(dlat/2) + cos(radians(lat1)) * cos(radians(lat2)) * sin(dlng/2) * sin(dlng/2);
c := 2 * atan2(sqrt(a), sqrt(1-a));
RETURN r * c;
END;
$$;


ALTER FUNCTION "public"."calculate_distance"("lat1" numeric, "lng1" numeric, "lat2" numeric, "lng2" numeric) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."check_contact_rate_limit"("p_identifier" "text", "p_max_attempts" integer DEFAULT 3, "p_window_hours" integer DEFAULT 1) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
DECLARE
v_record RECORD;
v_window_start timestamptz;
v_allowed boolean;
BEGIN
v_window_start := now() - (p_window_hours || ' hours')::interval;

SELECT * INTO v_record
FROM contact_rate_limits
WHERE identifier = p_identifier
AND last_attempt > v_window_start;

IF v_record IS NULL THEN
INSERT INTO contact_rate_limits (identifier, submission_count, first_attempt, last_attempt)
VALUES (p_identifier, 1, now(), now());

RETURN jsonb_build_object(
'allowed', true,
'remaining', p_max_attempts - 1,
'reset_at', now() + (p_window_hours || ' hours')::interval
);
ELSIF v_record.submission_count >= p_max_attempts THEN
RETURN jsonb_build_object(
'allowed', false,
'remaining', 0,
'reset_at', v_record.first_attempt + (p_window_hours || ' hours')::interval,
'retry_after', EXTRACT(EPOCH FROM (v_record.first_attempt + (p_window_hours || ' hours')::interval - now()))
);
ELSE
UPDATE contact_rate_limits
SET submission_count = submission_count + 1,
last_attempt = now()
WHERE id = v_record.id;

RETURN jsonb_build_object(
'allowed', true,
'remaining', p_max_attempts - v_record.submission_count - 1,
'reset_at', v_record.first_attempt + (p_window_hours || ' hours')::interval
);
END IF;
END;
$$;


ALTER FUNCTION "public"."check_contact_rate_limit"("p_identifier" "text", "p_max_attempts" integer, "p_window_hours" integer) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."cleanup_expired_password_reset_tokens"() RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
BEGIN
DELETE FROM password_reset_tokens
WHERE expires_at < now() - interval '24 hours';
END;
$$;


ALTER FUNCTION "public"."cleanup_expired_password_reset_tokens"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."cleanup_expired_verification_tokens"() RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
BEGIN
DELETE FROM email_verification_tokens
WHERE expires_at < now() - interval '7 days';
END;
$$;


ALTER FUNCTION "public"."cleanup_expired_verification_tokens"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."cleanup_old_contact_rate_limits"() RETURNS integer
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
DECLARE
v_deleted_count integer;
BEGIN
DELETE FROM contact_rate_limits
WHERE last_attempt < now() - interval '24 hours';

GET DIAGNOSTICS v_deleted_count = ROW_COUNT;
RETURN v_deleted_count;
END;
$$;


ALTER FUNCTION "public"."cleanup_old_contact_rate_limits"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."cleanup_old_contact_submissions"() RETURNS integer
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
DECLARE
v_deleted_count integer;
BEGIN
DELETE FROM contact_submissions
WHERE status = 'archived'
AND updated_at < now() - interval '90 days';

GET DIAGNOSTICS v_deleted_count = ROW_COUNT;
RETURN v_deleted_count;
END;
$$;


ALTER FUNCTION "public"."cleanup_old_contact_submissions"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."cleanup_old_searches"() RETURNS "void"
    LANGUAGE "plpgsql"
    AS $$
BEGIN
DELETE FROM recent_searches
WHERE created_at < NOW() - INTERVAL '30 days';
END;
$$;


ALTER FUNCTION "public"."cleanup_old_searches"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."debug_local_hero_permissions"("check_user_id" "uuid", "check_restaurant_id" "uuid") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
DECLARE
  result jsonb;
  user_role text;
  jwt_role text;
  restaurant_city text;
  has_city_assignment boolean;
  has_ownership boolean;
BEGIN
  -- Get user's role from user_profiles
  SELECT role INTO user_role
  FROM user_profiles
  WHERE id = check_user_id;
  
  -- Get role from JWT (if this returns null, JWT doesn't have the role)
  SELECT (auth.jwt() -> 'app_metadata' ->> 'role') INTO jwt_role
  WHERE auth.uid() = check_user_id;
  
  -- Get restaurant's city
  SELECT city INTO restaurant_city
  FROM restaurants
  WHERE id = check_restaurant_id;
  
  -- Check city assignment
  SELECT EXISTS (
    SELECT 1 FROM local_hero_assignments
    WHERE user_id = check_user_id
      AND city_name = restaurant_city
      AND is_active = true
  ) INTO has_city_assignment;
  
  -- Check ownership
  SELECT EXISTS (
    SELECT 1 FROM restaurant_ownership
    WHERE owner_id = check_user_id
      AND restaurant_id = check_restaurant_id
      AND verified = true
  ) INTO has_ownership;
  
  -- Build result
  result := jsonb_build_object(
    'user_id', check_user_id,
    'restaurant_id', check_restaurant_id,
    'restaurant_city', restaurant_city,
    'user_role_in_profiles', user_role,
    'user_role_in_jwt', COALESCE(jwt_role, 'NOT SET'),
    'has_city_assignment', has_city_assignment,
    'has_ownership', has_ownership,
    'can_update', (
      (user_role = 'local_hero' OR jwt_role = 'local_hero') AND
      (has_city_assignment OR has_ownership)
    )
  );
  
  RETURN result;
END;
$$;


ALTER FUNCTION "public"."debug_local_hero_permissions"("check_user_id" "uuid", "check_restaurant_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."decrement_likes"("restaurant_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
BEGIN
UPDATE restaurants
SET likes_count = GREATEST(COALESCE(likes_count, 0) - 1, 0)
WHERE id = restaurant_id;
END;
$$;


ALTER FUNCTION "public"."decrement_likes"("restaurant_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."ensure_single_featured_image"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
BEGIN
IF NEW.is_featured = true THEN
UPDATE restaurant_images
SET is_featured = false
WHERE restaurant_id = NEW.restaurant_id
AND id != NEW.id
AND is_featured = true;
END IF;
RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."ensure_single_featured_image"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_nearby_baby_change_restaurants"("user_lat" numeric, "user_lng" numeric, "radius_km" integer DEFAULT 50) RETURNS TABLE("id" "uuid", "name" "text", "cuisine" "text", "likes_count" integer, "address" "text", "image_url" "text", "latitude" numeric, "longitude" numeric, "distance" numeric)
    LANGUAGE "plpgsql"
    AS $$
BEGIN
RETURN QUERY
SELECT
r.id,
r.name,
r.cuisine,
r.likes_count,
r.address,
r.image_url,
r.latitude,
r.longitude,
calculate_distance(user_lat, user_lng, r.latitude, r.longitude) as distance
FROM restaurants r
WHERE r.visible = true
AND calculate_distance(user_lat, user_lng, r.latitude, r.longitude) <= radius_km
AND (r.baby_change_mens = true OR r.baby_change_womens = true OR r.baby_change_unisex = true)
ORDER BY
(calculate_distance(user_lat, user_lng, r.latitude, r.longitude) * 0.3) + ((50 - LEAST(r.likes_count, 50)) * 0.7) ASC
LIMIT 20;
END;
$$;


ALTER FUNCTION "public"."get_nearby_baby_change_restaurants"("user_lat" numeric, "user_lng" numeric, "radius_km" integer) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_nearby_restaurants"("user_lat" numeric, "user_lng" numeric, "radius_km" integer DEFAULT 50, "filter_column" "text" DEFAULT NULL::"text", "filter_value" boolean DEFAULT true) RETURNS TABLE("id" "uuid", "name" "text", "cuisine" "text", "likes_count" integer, "address" "text", "image_url" "text", "latitude" numeric, "longitude" numeric, "distance" numeric)
    LANGUAGE "plpgsql"
    AS $$
BEGIN
RETURN QUERY
SELECT
r.id,
r.name,
r.cuisine,
r.likes_count,
r.address,
r.image_url,
r.latitude,
r.longitude,
calculate_distance(user_lat, user_lng, r.latitude, r.longitude) as distance
FROM restaurants r
WHERE r.visible = true
AND calculate_distance(user_lat, user_lng, r.latitude, r.longitude) <= radius_km
AND (
filter_column IS NULL OR
(filter_column = 'high_chairs' AND r.high_chairs = filter_value) OR
(filter_column = 'dog_friendly' AND r.dog_friendly = filter_value)
)
ORDER BY
(calculate_distance(user_lat, user_lng, r.latitude, r.longitude) * 0.3) + ((50 - LEAST(r.likes_count, 50)) * 0.7) ASC
LIMIT 20;
END;
$$;


ALTER FUNCTION "public"."get_nearby_restaurants"("user_lat" numeric, "user_lng" numeric, "radius_km" integer, "filter_column" "text", "filter_value" boolean) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_user_subscription_plan"("user_uuid" "uuid") RETURNS "text"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
DECLARE
plan text;
BEGIN
SELECT plan_type INTO plan
FROM subscriptions
WHERE user_id = user_uuid AND status = 'active';

RETURN COALESCE(plan, 'free');
END;
$$;


ALTER FUNCTION "public"."get_user_subscription_plan"("user_uuid" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."handle_new_user"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
BEGIN
INSERT INTO public.user_profiles (id, email, full_name, avatar_url, role)
VALUES (
NEW.id,
NEW.email,
COALESCE(NEW.raw_user_meta_data->>'full_name', ''),
COALESCE(
NEW.raw_user_meta_data->>'avatar_url',
NEW.raw_user_meta_data->>'picture'
),
COALESCE(NEW.raw_app_meta_data->>'role', 'customer')
)
ON CONFLICT (id) DO NOTHING;

RETURN NEW;
EXCEPTION
WHEN OTHERS THEN
RAISE WARNING 'Error creating user profile: %', SQLERRM;
RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."handle_new_user"() OWNER TO "postgres";


COMMENT ON FUNCTION "public"."handle_new_user"() IS 'Automatically creates user profile when new user signs up. Does NOT update auth.users to avoid deadlock. Sets role to customer by default.';



CREATE OR REPLACE FUNCTION "public"."increment_coupon_usage"("coupon_uuid" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
BEGIN
UPDATE coupons
SET current_usage = current_usage + 1
WHERE id = coupon_uuid;
END;
$$;


ALTER FUNCTION "public"."increment_coupon_usage"("coupon_uuid" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."increment_likes"("restaurant_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
BEGIN
UPDATE restaurants
SET likes_count = COALESCE(likes_count, 0) + 1
WHERE id = restaurant_id;
END;
$$;


ALTER FUNCTION "public"."increment_likes"("restaurant_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."is_admin"() RETURNS boolean
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    AS $$
BEGIN
RETURN EXISTS (
SELECT 1
FROM user_profiles
WHERE id = auth.uid()
AND role = 'admin'
);
END;
$$;


ALTER FUNCTION "public"."is_admin"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."is_restaurant_owner"("user_uuid" "uuid", "restaurant_uuid" "uuid") RETURNS boolean
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
BEGIN
RETURN EXISTS (
SELECT 1 FROM restaurant_ownership
WHERE owner_id = user_uuid AND restaurant_id = restaurant_uuid
);
END;
$$;


ALTER FUNCTION "public"."is_restaurant_owner"("user_uuid" "uuid", "restaurant_uuid" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."log_outseta_sync_attempt"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
BEGIN
BEGIN
INSERT INTO public.outseta_sync_log (user_id, email, sync_status)
VALUES (NEW.id, NEW.email, 'pending')
ON CONFLICT (user_id) DO NOTHING;
EXCEPTION
WHEN OTHERS THEN
RAISE WARNING 'Failed to log Outseta sync attempt for user %: %', NEW.email, SQLERRM;
END;

RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."log_outseta_sync_attempt"() OWNER TO "postgres";


COMMENT ON FUNCTION "public"."log_outseta_sync_attempt"() IS 'Logs initial sync attempt to outseta_sync_log table for monitoring.';



CREATE OR REPLACE FUNCTION "public"."prevent_auto_verified_ownership"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
BEGIN
IF NEW.verified = true AND NOT EXISTS (
SELECT 1 FROM user_profiles
WHERE id = auth.uid()
AND role IN ('admin', 'local_hero')
) THEN
NEW.verified = false;
END IF;

RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."prevent_auto_verified_ownership"() OWNER TO "postgres";


COMMENT ON FUNCTION "public"."prevent_auto_verified_ownership"() IS 'Prevents users from auto-verifying restaurant ownership unless they are admin or local_hero. Regular users must wait for admin approval.';



CREATE OR REPLACE FUNCTION "public"."sync_role_to_jwt"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
BEGIN
  -- When role is updated in user_profiles, sync to auth.users
  IF NEW.role IS DISTINCT FROM OLD.role THEN
    UPDATE auth.users
    SET raw_app_meta_data = 
      COALESCE(raw_app_meta_data, '{}'::jsonb) || 
      jsonb_build_object('role', NEW.role)
    WHERE id = NEW.id;
    
    RAISE NOTICE 'Synced role % to JWT for user %', NEW.role, NEW.id;
  END IF;
  
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."sync_role_to_jwt"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."sync_user_to_outseta_unusedbackup"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$DECLARE
supabase_url text := TG_ARGV[0];
request_id uuid;
BEGIN
BEGIN
IF NEW.email IS NULL OR NEW.email = '' THEN
RAISE NOTICE 'Skipping Outseta sync for user % - no email', NEW.id;
RETURN NEW;
END IF;

RAISE NOTICE 'Triggering Outseta sync for user: % (email: %)', NEW.id, NEW.email;

BEGIN
SELECT INTO request_id net.http_post(
url := supabase_url || '/functions/v1/outseta-sync',
headers := jsonb_build_object(
'Content-Type', 'application/json'
),
body := jsonb_build_object(
'user_id', NEW.id::text,
'email', NEW.email,
'full_name', COALESCE(NEW.full_name, split_part(NEW.email, '@', 1)),
'created_at', COALESCE(NEW.created_at, now())::text
)
);

RAISE NOTICE 'Outseta sync queued with request_id: %', request_id;

EXCEPTION
WHEN undefined_function THEN
RAISE NOTICE 'pg_net not available, Outseta sync skipped (non-critical)';

WHEN OTHERS THEN
RAISE WARNING 'Outseta sync failed for user %: %', NEW.email, SQLERRM;
END;

EXCEPTION
WHEN OTHERS THEN
RAISE WARNING 'Fatal error in Outseta sync for user %: %', NEW.email, SQLERRM;
END;

RETURN NEW;
END;$$;


ALTER FUNCTION "public"."sync_user_to_outseta_unusedbackup"() OWNER TO "postgres";


COMMENT ON FUNCTION "public"."sync_user_to_outseta_unusedbackup"() IS 'Asynchronously syncs new user to Outseta CRM. Falls back gracefully if pg_net is unavailable.';



CREATE OR REPLACE FUNCTION "public"."update_blog_articles_updated_at"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
BEGIN
NEW.updated_at = now();
RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."update_blog_articles_updated_at"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."update_city_requests_updated_at"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
BEGIN
NEW.updated_at = now();
RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."update_city_requests_updated_at"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."update_contact_submissions_updated_at"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
BEGIN
NEW.updated_at = now();
RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."update_contact_submissions_updated_at"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."update_restaurant_images_updated_at"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
BEGIN
NEW.updated_at = now();
RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."update_restaurant_images_updated_at"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."update_restaurant_likes_count"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
BEGIN
IF (TG_OP = 'INSERT') THEN
UPDATE restaurants 
SET likes_count = likes_count + 1 
WHERE id = NEW.restaurant_id;
RETURN NEW;
ELSIF (TG_OP = 'DELETE') THEN
UPDATE restaurants 
SET likes_count = GREATEST(likes_count - 1, 0)
WHERE id = OLD.restaurant_id;
RETURN OLD;
END IF;
RETURN NULL;
END;
$$;


ALTER FUNCTION "public"."update_restaurant_likes_count"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."update_restaurant_rating"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
BEGIN
UPDATE restaurants
SET 
rating = (
SELECT COALESCE(AVG(rating), 0)
FROM reviews
WHERE restaurant_id = COALESCE(NEW.restaurant_id, OLD.restaurant_id)
),
review_count = (
SELECT COUNT(*)
FROM reviews
WHERE restaurant_id = COALESCE(NEW.restaurant_id, OLD.restaurant_id)
),
updated_at = now()
WHERE id = COALESCE(NEW.restaurant_id, OLD.restaurant_id);

RETURN COALESCE(NEW, OLD);
END;
$$;


ALTER FUNCTION "public"."update_restaurant_rating"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."verify_restaurant_ownership"("restaurant_uuid" "uuid", "user_uuid" "uuid" DEFAULT "auth"."uid"()) RETURNS boolean
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
BEGIN
RETURN EXISTS (
SELECT 1 FROM restaurant_ownership
WHERE restaurant_id = restaurant_uuid
AND owner_id = user_uuid
AND verified = true
) OR EXISTS (
SELECT 1 FROM user_profiles
WHERE id = user_uuid
AND role = 'admin'
);
END;
$$;


ALTER FUNCTION "public"."verify_restaurant_ownership"("restaurant_uuid" "uuid", "user_uuid" "uuid") OWNER TO "postgres";

SET default_tablespace = '';

SET default_table_access_method = "heap";


CREATE TABLE IF NOT EXISTS "public"."audit_logs" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid",
    "action" "text" NOT NULL,
    "table_name" "text" NOT NULL,
    "record_id" "uuid",
    "old_data" "jsonb",
    "new_data" "jsonb",
    "ip_address" "inet",
    "user_agent" "text",
    "created_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."audit_logs" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."blog_articles" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "title" "text" NOT NULL,
    "slug" "text" NOT NULL,
    "excerpt" "text",
    "content" "text" NOT NULL,
    "hero_image_url" "text",
    "category" "text",
    "author_id" "uuid",
    "published" boolean DEFAULT false,
    "published_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    "meta_description" "text",
    "featured" boolean DEFAULT false,
    "author_name" "text"
);


ALTER TABLE "public"."blog_articles" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."city_requests" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "city_name" "text" NOT NULL,
    "reason" "text" NOT NULL,
    "email" "text",
    "user_id" "uuid",
    "status" "text" DEFAULT 'pending'::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    "admin_notes" "text",
    CONSTRAINT "city_requests_status_check" CHECK (("status" = ANY (ARRAY['pending'::"text", 'approved'::"text", 'rejected'::"text"])))
);


ALTER TABLE "public"."city_requests" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."contact_rate_limits" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "identifier" "text" NOT NULL,
    "submission_count" integer DEFAULT 1,
    "first_attempt" timestamp with time zone DEFAULT "now"(),
    "last_attempt" timestamp with time zone DEFAULT "now"(),
    "created_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."contact_rate_limits" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."contact_submissions" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "name" "text" NOT NULL,
    "email" "text" NOT NULL,
    "subject" "text" NOT NULL,
    "message" "text" NOT NULL,
    "status" "text" DEFAULT 'new'::"text",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    "phone" "text",
    CONSTRAINT "contact_email_length" CHECK (("length"("email") <= 255)),
    CONSTRAINT "contact_message_length" CHECK (("length"("message") <= 5000)),
    CONSTRAINT "contact_name_length" CHECK (("length"("name") <= 100)),
    CONSTRAINT "contact_subject_length" CHECK (("length"("subject") <= 200)),
    CONSTRAINT "contact_submissions_status_check" CHECK (("status" = ANY (ARRAY['new'::"text", 'read'::"text", 'replied'::"text", 'archived'::"text"])))
);


ALTER TABLE "public"."contact_submissions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."coupon_redemptions" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "coupon_id" "uuid" NOT NULL,
    "customer_email" "text",
    "redeemed_at" timestamp with time zone DEFAULT "now"(),
    "order_value" numeric(10,2)
);


ALTER TABLE "public"."coupon_redemptions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."coupons" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "restaurant_id" "uuid" NOT NULL,
    "code" "text" NOT NULL,
    "discount_type" "text" NOT NULL,
    "discount_value" numeric(10,2) NOT NULL,
    "valid_from" timestamp with time zone DEFAULT "now"() NOT NULL,
    "valid_to" timestamp with time zone NOT NULL,
    "usage_limit" integer,
    "current_usage" integer DEFAULT 0,
    "terms" "text",
    "active" boolean DEFAULT true,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    "offer_days" smallint[],
    "offer_start_time" time without time zone,
    "offer_end_time" time without time zone,
    CONSTRAINT "coupons_discount_type_check" CHECK (("discount_type" = ANY (ARRAY['percentage'::"text", 'fixed_amount'::"text", 'kids_meal'::"text"])))
);


ALTER TABLE "public"."coupons" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."email_verification_tokens" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "email" "text" NOT NULL,
    "token" "text" NOT NULL,
    "expires_at" timestamp with time zone NOT NULL,
    "used_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."email_verification_tokens" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."favorites" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "restaurant_id" "uuid" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"()
)
WITH ("parallel_workers"='2');


ALTER TABLE "public"."favorites" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."home_survey_responses" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "choice" "text" NOT NULL,
    "city" "text",
    "email" "text",
    "other_text" "text",
    "page_path" "text",
    "user_id" "uuid",
    "created_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "home_survey_responses_choice_check" CHECK (("choice" = ANY (ARRAY['more_restaurants'::"text", 'add_city'::"text", 'deals'::"text", 'parent_reviews'::"text", 'other'::"text"]))),
    CONSTRAINT "home_survey_responses_city_check" CHECK (("char_length"("city") <= 120)),
    CONSTRAINT "home_survey_responses_email_check" CHECK (("char_length"("email") <= 254)),
    CONSTRAINT "home_survey_responses_other_text_check" CHECK (("char_length"("other_text") <= 1000)),
    CONSTRAINT "home_survey_responses_page_path_check" CHECK (("char_length"("page_path") <= 300))
);


ALTER TABLE "public"."home_survey_responses" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."local_hero_applications" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid",
    "city" "text",
    "experience" "text",
    "motivation" "text" NOT NULL,
    "social_media" "text",
    "status" "text" DEFAULT 'pending'::"text" NOT NULL,
    "submitted_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "reviewed_at" timestamp with time zone,
    "reviewed_by" "uuid",
    "notes" "text",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    "email" "text",
    "full_name" "text",
    "city_preference" "text",
    "bank_details" "jsonb",
    CONSTRAINT "local_hero_applications_status_check" CHECK (("status" = ANY (ARRAY['pending'::"text", 'approved'::"text", 'rejected'::"text"]))),
    CONSTRAINT "local_hero_applications_user_or_email_check" CHECK ((("user_id" IS NOT NULL) OR (("email" IS NOT NULL) AND ("full_name" IS NOT NULL))))
);


ALTER TABLE "public"."local_hero_applications" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."local_hero_assignments" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "city_name" "text" NOT NULL,
    "is_active" boolean DEFAULT true,
    "assigned_at" timestamp with time zone DEFAULT "now"(),
    "created_at" timestamp with time zone DEFAULT "now"()
);
ALTER TABLE ONLY "public"."local_hero_assignments" ALTER COLUMN "city_name" SET STATISTICS 1000;


ALTER TABLE "public"."local_hero_assignments" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."local_hero_earnings" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "local_hero_id" "uuid" NOT NULL,
    "restaurant_id" "uuid",
    "transaction_type" "text" DEFAULT 'view'::"text" NOT NULL,
    "amount" numeric(10,2) DEFAULT 0.00 NOT NULL,
    "status" "text" DEFAULT 'pending'::"text" NOT NULL,
    "date" "date" DEFAULT CURRENT_DATE NOT NULL,
    "notes" "text",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "paid_at" timestamp with time zone,
    CONSTRAINT "valid_status" CHECK (("status" = ANY (ARRAY['pending'::"text", 'paid'::"text", 'cancelled'::"text"]))),
    CONSTRAINT "valid_transaction_type" CHECK (("transaction_type" = ANY (ARRAY['view'::"text", 'click'::"text", 'phone_call'::"text", 'direction'::"text", 'website_visit'::"text", 'conversion'::"text", 'bonus'::"text"])))
);


ALTER TABLE "public"."local_hero_earnings" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."marketing_campaigns" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "restaurant_id" "uuid" NOT NULL,
    "campaign_type" "text" NOT NULL,
    "start_date" timestamp with time zone NOT NULL,
    "end_date" timestamp with time zone NOT NULL,
    "budget" numeric(10,2),
    "impressions" integer DEFAULT 0,
    "clicks" integer DEFAULT 0,
    "active" boolean DEFAULT true,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "marketing_campaigns_campaign_type_check" CHECK (("campaign_type" = ANY (ARRAY['featured'::"text", 'priority'::"text", 'boost'::"text"])))
);


ALTER TABLE "public"."marketing_campaigns" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."newsletter_subscribers" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "email" "text" NOT NULL,
    "status" "text" DEFAULT 'subscribed'::"text" NOT NULL,
    "source" "text" DEFAULT 'blog_popup'::"text",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "unsubscribed_at" timestamp with time zone,
    CONSTRAINT "newsletter_subscribers_email_check" CHECK (("length"("email") <= 255)),
    CONSTRAINT "newsletter_subscribers_status_check" CHECK (("status" = ANY (ARRAY['subscribed'::"text", 'unsubscribed'::"text"])))
);


ALTER TABLE "public"."newsletter_subscribers" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."notifications" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "type" "text" NOT NULL,
    "title" "text" NOT NULL,
    "message" "text" NOT NULL,
    "action_url" "text",
    "read" boolean DEFAULT false,
    "created_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "notifications_type_check" CHECK (("type" = ANY (ARRAY['coupon_redeemed'::"text", 'payment_due'::"text", 'payment_failed'::"text", 'restaurant_published'::"text", 'verification_approved'::"text", 'weekly_summary'::"text", 'marketing_tip'::"text"])))
);


ALTER TABLE "public"."notifications" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."outseta_sync_log" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "email" "text" NOT NULL,
    "sync_status" "text" DEFAULT 'pending'::"text" NOT NULL,
    "outseta_person_id" "text",
    "error_message" "text",
    "synced_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."outseta_sync_log" OWNER TO "postgres";


COMMENT ON TABLE "public"."outseta_sync_log" IS 'Tracks Outseta CRM sync status for each user. Admins can query this to monitor sync health.';



CREATE TABLE IF NOT EXISTS "public"."password_reset_tokens" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid",
    "email" "text" NOT NULL,
    "token" "text" NOT NULL,
    "expires_at" timestamp with time zone NOT NULL,
    "used_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."password_reset_tokens" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."rate_limits" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "identifier" "text" NOT NULL,
    "endpoint" "text" NOT NULL,
    "request_count" integer DEFAULT 1,
    "window_start" timestamp with time zone DEFAULT "now"(),
    "created_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."rate_limits" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."recent_searches" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid",
    "session_id" "text",
    "search_query" "text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."recent_searches" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."restaurant_analytics" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "restaurant_id" "uuid" NOT NULL,
    "date" "date" NOT NULL,
    "views" integer DEFAULT 0,
    "profile_clicks" integer DEFAULT 0,
    "direction_requests" integer DEFAULT 0,
    "phone_clicks" integer DEFAULT 0,
    "website_clicks" integer DEFAULT 0,
    "created_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."restaurant_analytics" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."restaurant_gallery" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "restaurant_id" "uuid" NOT NULL,
    "image_url" "text" NOT NULL,
    "caption" "text",
    "alt_text" "text",
    "display_order" integer DEFAULT 0,
    "is_hero" boolean DEFAULT false,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "social_media_consent" boolean DEFAULT false NOT NULL
);


ALTER TABLE "public"."restaurant_gallery" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."restaurant_images" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "restaurant_id" "uuid" NOT NULL,
    "image_url" "text" NOT NULL,
    "is_featured" boolean DEFAULT false,
    "display_order" integer DEFAULT 0,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."restaurant_images" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."restaurant_ownership" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "owner_id" "uuid" NOT NULL,
    "restaurant_id" "uuid" NOT NULL,
    "permission_level" "text" DEFAULT 'owner'::"text",
    "is_primary_owner" boolean DEFAULT false,
    "verified" boolean DEFAULT false,
    "created_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "restaurant_ownership_permission_level_check" CHECK (("permission_level" = ANY (ARRAY['owner'::"text", 'manager'::"text", 'viewer'::"text"])))
);


ALTER TABLE "public"."restaurant_ownership" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."restaurant_social_links" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "restaurant_id" "uuid" NOT NULL,
    "platform" "text" NOT NULL,
    "url" "text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "restaurant_social_links_platform_check" CHECK (("platform" = ANY (ARRAY['facebook'::"text", 'instagram'::"text", 'twitter'::"text", 'tiktok'::"text", 'yelp'::"text"])))
);


ALTER TABLE "public"."restaurant_social_links" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."restaurant_suggestions" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "name" "text" NOT NULL,
    "cuisine" "text" NOT NULL,
    "address" "text" NOT NULL,
    "city" "text" NOT NULL,
    "postcode" "text",
    "phone" "text",
    "website" "text",
    "description" "text",
    "status" "text" DEFAULT 'pending'::"text",
    "admin_notes" "text",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    "local_hero_recommendation" "text",
    "restaurant_id" "uuid",
    CONSTRAINT "restaurant_suggestions_status_check" CHECK (("status" = ANY (ARRAY['pending'::"text", 'approved'::"text", 'rejected'::"text"])))
);


ALTER TABLE "public"."restaurant_suggestions" OWNER TO "postgres";


COMMENT ON COLUMN "public"."restaurant_suggestions"."restaurant_id" IS 'Links to the restaurant created from this suggestion when converted';



CREATE TABLE IF NOT EXISTS "public"."restaurants" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "name" "text" NOT NULL,
    "slug" "text" NOT NULL,
    "cuisine" "text" NOT NULL,
    "rating" numeric(3,2) DEFAULT 0,
    "review_count" integer DEFAULT 0,
    "price_level" integer,
    "address" "text" NOT NULL,
    "latitude" numeric(10,8) NOT NULL,
    "longitude" numeric(11,8) NOT NULL,
    "image_url" "text",
    "nugget_verified" boolean DEFAULT false,
    "kids_menu" boolean DEFAULT false,
    "high_chairs" boolean DEFAULT false,
    "changing_table" boolean DEFAULT false,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    "opening_times" "jsonb" DEFAULT '{}'::"jsonb",
    "city" "text",
    "country" "text",
    "google_maps_url" "text",
    "website_url" "text",
    "wheelchair_access" boolean DEFAULT false,
    "outdoor_seating" boolean DEFAULT false,
    "playground_nearby" boolean DEFAULT false,
    "kids_coloring" boolean DEFAULT false,
    "games_available" boolean DEFAULT false,
    "kids_play_space" boolean DEFAULT false,
    "kids_potty_toilet" boolean DEFAULT false,
    "teen_favourite" boolean DEFAULT false,
    "free_kids_meal" boolean DEFAULT false,
    "one_pound_kids_meal" boolean DEFAULT false,
    "baby_change_womens" boolean DEFAULT false,
    "baby_change_mens" boolean DEFAULT false,
    "baby_change_unisex" boolean DEFAULT false,
    "pram_storage" boolean DEFAULT false,
    "air_conditioning" boolean DEFAULT false,
    "dog_friendly" boolean DEFAULT false,
    "vegetarian_options" boolean DEFAULT false,
    "vegan_options" boolean DEFAULT false,
    "gluten_free_options" boolean DEFAULT false,
    "halal" boolean DEFAULT false,
    "kosher" boolean DEFAULT false,
    "healthy_options" boolean DEFAULT false,
    "small_plates" boolean DEFAULT false,
    "takeaway" boolean DEFAULT false,
    "quick_service" boolean DEFAULT false,
    "good_for_groups" boolean DEFAULT false,
    "fun_quirky" boolean DEFAULT false,
    "relaxed" boolean DEFAULT false,
    "buzzy" boolean DEFAULT false,
    "posh" boolean DEFAULT false,
    "friendly_staff" boolean DEFAULT false,
    "tourist_attraction_nearby" boolean DEFAULT false,
    "visible" boolean DEFAULT true,
    "phone" "text",
    "description" "text",
    "likes_count" integer DEFAULT 0,
    "booking_url" "text",
    "google_place_id" "text",
    "added_by_user_id" "uuid",
    "owner_verified" boolean DEFAULT false NOT NULL,
    "state" "text",
    CONSTRAINT "restaurants_price_level_check" CHECK ((("price_level" >= 1) AND ("price_level" <= 4)))
)
WITH ("parallel_workers"='4', "fillfactor"='90');
ALTER TABLE ONLY "public"."restaurants" ALTER COLUMN "slug" SET STATISTICS 500;
ALTER TABLE ONLY "public"."restaurants" ALTER COLUMN "cuisine" SET STATISTICS 1000;
ALTER TABLE ONLY "public"."restaurants" ALTER COLUMN "rating" SET STATISTICS 500;
ALTER TABLE ONLY "public"."restaurants" ALTER COLUMN "city" SET STATISTICS 1000;
ALTER TABLE ONLY "public"."restaurants" ALTER COLUMN "visible" SET STATISTICS 500;


ALTER TABLE "public"."restaurants" OWNER TO "postgres";


COMMENT ON TABLE "public"."restaurants" IS 'Restaurant data with strict RLS policies. Only admins and verified owners can update restaurants.
The likes_count column should ONLY be modified via increment_likes() and decrement_likes() RPC functions,
which use SECURITY DEFINER to bypass RLS for atomic updates.';



COMMENT ON COLUMN "public"."restaurants"."google_place_id" IS 'Google Places API Place ID for this restaurant';



CREATE TABLE IF NOT EXISTS "public"."reviews" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "restaurant_id" "uuid" NOT NULL,
    "rating" integer,
    "comment" "text",
    "visit_date" "date",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    "liked" boolean DEFAULT false
)
WITH ("parallel_workers"='2');
ALTER TABLE ONLY "public"."reviews" ALTER COLUMN "user_id" SET STATISTICS 500;
ALTER TABLE ONLY "public"."reviews" ALTER COLUMN "restaurant_id" SET STATISTICS 1000;


ALTER TABLE "public"."reviews" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."stripe_customers" (
    "id" bigint NOT NULL,
    "user_id" "uuid" NOT NULL,
    "customer_id" "text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    "deleted_at" timestamp with time zone
);


ALTER TABLE "public"."stripe_customers" OWNER TO "postgres";


ALTER TABLE "public"."stripe_customers" ALTER COLUMN "id" ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME "public"."stripe_customers_id_seq"
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);



CREATE TABLE IF NOT EXISTS "public"."stripe_orders" (
    "id" bigint NOT NULL,
    "checkout_session_id" "text" NOT NULL,
    "payment_intent_id" "text" NOT NULL,
    "customer_id" "text" NOT NULL,
    "amount_subtotal" bigint NOT NULL,
    "amount_total" bigint NOT NULL,
    "currency" "text" NOT NULL,
    "payment_status" "text" NOT NULL,
    "status" "public"."stripe_order_status" DEFAULT 'pending'::"public"."stripe_order_status" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    "deleted_at" timestamp with time zone
);


ALTER TABLE "public"."stripe_orders" OWNER TO "postgres";


ALTER TABLE "public"."stripe_orders" ALTER COLUMN "id" ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME "public"."stripe_orders_id_seq"
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);



CREATE TABLE IF NOT EXISTS "public"."stripe_subscriptions" (
    "id" bigint NOT NULL,
    "customer_id" "text" NOT NULL,
    "subscription_id" "text",
    "price_id" "text",
    "current_period_start" bigint,
    "current_period_end" bigint,
    "cancel_at_period_end" boolean DEFAULT false,
    "payment_method_brand" "text",
    "payment_method_last4" "text",
    "status" "public"."stripe_subscription_status" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    "deleted_at" timestamp with time zone
);


ALTER TABLE "public"."stripe_subscriptions" OWNER TO "postgres";


ALTER TABLE "public"."stripe_subscriptions" ALTER COLUMN "id" ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME "public"."stripe_subscriptions_id_seq"
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);



CREATE OR REPLACE VIEW "public"."stripe_user_orders" WITH ("security_invoker"='true') AS
 SELECT "c"."customer_id",
    "o"."id" AS "order_id",
    "o"."checkout_session_id",
    "o"."payment_intent_id",
    "o"."amount_subtotal",
    "o"."amount_total",
    "o"."currency",
    "o"."payment_status",
    "o"."status" AS "order_status",
    "o"."created_at" AS "order_date"
   FROM ("public"."stripe_customers" "c"
     LEFT JOIN "public"."stripe_orders" "o" ON (("c"."customer_id" = "o"."customer_id")))
  WHERE (("c"."user_id" = "auth"."uid"()) AND ("c"."deleted_at" IS NULL) AND ("o"."deleted_at" IS NULL));


ALTER VIEW "public"."stripe_user_orders" OWNER TO "postgres";


CREATE OR REPLACE VIEW "public"."stripe_user_subscriptions" WITH ("security_invoker"='true') AS
 SELECT "c"."customer_id",
    "s"."subscription_id",
    "s"."status" AS "subscription_status",
    "s"."price_id",
    "s"."current_period_start",
    "s"."current_period_end",
    "s"."cancel_at_period_end",
    "s"."payment_method_brand",
    "s"."payment_method_last4"
   FROM ("public"."stripe_customers" "c"
     LEFT JOIN "public"."stripe_subscriptions" "s" ON (("c"."customer_id" = "s"."customer_id")))
  WHERE (("c"."user_id" = "auth"."uid"()) AND ("c"."deleted_at" IS NULL) AND ("s"."deleted_at" IS NULL));


ALTER VIEW "public"."stripe_user_subscriptions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."subscription_features" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "subscription_type" "text" NOT NULL,
    "plan_tier" "text" NOT NULL,
    "feature_key" "text" NOT NULL,
    "feature_value" "text" NOT NULL,
    "feature_limit" integer,
    "description" "text",
    "created_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."subscription_features" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."subscriptions" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "plan_type" "text" DEFAULT 'free'::"text" NOT NULL,
    "status" "text" DEFAULT 'active'::"text" NOT NULL,
    "stripe_customer_id" "text",
    "stripe_subscription_id" "text",
    "current_period_start" timestamp with time zone,
    "current_period_end" timestamp with time zone,
    "cancel_at_period_end" boolean DEFAULT false,
    "trial_end" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    "subscription_type" "text" DEFAULT 'customer_subscription'::"text",
    "plan_tier" "text" DEFAULT 'free'::"text",
    CONSTRAINT "subscriptions_plan_tier_check" CHECK (("plan_tier" = ANY (ARRAY['free'::"text", 'pro'::"text"]))),
    CONSTRAINT "subscriptions_plan_type_check" CHECK (("plan_type" = ANY (ARRAY['free'::"text", 'pro'::"text"]))),
    CONSTRAINT "subscriptions_status_check" CHECK (("status" = ANY (ARRAY['active'::"text", 'cancelled'::"text", 'expired'::"text", 'past_due'::"text"]))),
    CONSTRAINT "subscriptions_subscription_type_check" CHECK (("subscription_type" = ANY (ARRAY['customer_subscription'::"text", 'owner_subscription'::"text"])))
);


ALTER TABLE "public"."subscriptions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."usage_tracking" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "feature_key" "text" NOT NULL,
    "current_usage" integer DEFAULT 0,
    "period_start" timestamp with time zone NOT NULL,
    "period_end" timestamp with time zone NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."usage_tracking" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."user_profiles" (
    "id" "uuid" NOT NULL,
    "email" "text",
    "full_name" "text",
    "avatar_url" "text",
    "preferences" "jsonb" DEFAULT '{}'::"jsonb",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    "role" "text" DEFAULT 'customer'::"text",
    "website" "text",
    "marketing_opt_in" boolean DEFAULT false NOT NULL,
    CONSTRAINT "user_profiles_role_check" CHECK (("role" = ANY (ARRAY['customer'::"text", 'owner'::"text", 'admin'::"text", 'local_hero'::"text"])))
);
ALTER TABLE ONLY "public"."user_profiles" ALTER COLUMN "email" SET STATISTICS 500;
ALTER TABLE ONLY "public"."user_profiles" ALTER COLUMN "role" SET STATISTICS 500;


ALTER TABLE "public"."user_profiles" OWNER TO "postgres";


ALTER TABLE ONLY "public"."audit_logs"
    ADD CONSTRAINT "audit_logs_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."blog_articles"
    ADD CONSTRAINT "blog_articles_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."blog_articles"
    ADD CONSTRAINT "blog_articles_slug_key" UNIQUE ("slug");



ALTER TABLE ONLY "public"."city_requests"
    ADD CONSTRAINT "city_requests_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."contact_rate_limits"
    ADD CONSTRAINT "contact_rate_limits_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."contact_submissions"
    ADD CONSTRAINT "contact_submissions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."coupon_redemptions"
    ADD CONSTRAINT "coupon_redemptions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."coupons"
    ADD CONSTRAINT "coupons_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."coupons"
    ADD CONSTRAINT "coupons_restaurant_id_code_key" UNIQUE ("restaurant_id", "code");



ALTER TABLE ONLY "public"."email_verification_tokens"
    ADD CONSTRAINT "email_verification_tokens_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."email_verification_tokens"
    ADD CONSTRAINT "email_verification_tokens_token_key" UNIQUE ("token");



ALTER TABLE ONLY "public"."favorites"
    ADD CONSTRAINT "favorites_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."favorites"
    ADD CONSTRAINT "favorites_user_id_restaurant_id_key" UNIQUE ("user_id", "restaurant_id");



ALTER TABLE ONLY "public"."home_survey_responses"
    ADD CONSTRAINT "home_survey_responses_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."local_hero_applications"
    ADD CONSTRAINT "local_hero_applications_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."local_hero_assignments"
    ADD CONSTRAINT "local_hero_assignments_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."local_hero_earnings"
    ADD CONSTRAINT "local_hero_earnings_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."marketing_campaigns"
    ADD CONSTRAINT "marketing_campaigns_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."newsletter_subscribers"
    ADD CONSTRAINT "newsletter_subscribers_email_key" UNIQUE ("email");



ALTER TABLE ONLY "public"."newsletter_subscribers"
    ADD CONSTRAINT "newsletter_subscribers_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."notifications"
    ADD CONSTRAINT "notifications_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."outseta_sync_log"
    ADD CONSTRAINT "outseta_sync_log_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."outseta_sync_log"
    ADD CONSTRAINT "outseta_sync_log_user_id_key" UNIQUE ("user_id");



COMMENT ON CONSTRAINT "outseta_sync_log_user_id_key" ON "public"."outseta_sync_log" IS 'Ensures each user can only have one sync log entry. Used by ON CONFLICT clause in trigger.';



ALTER TABLE ONLY "public"."outseta_sync_log"
    ADD CONSTRAINT "outseta_sync_log_user_id_unique" UNIQUE ("user_id");



ALTER TABLE ONLY "public"."password_reset_tokens"
    ADD CONSTRAINT "password_reset_tokens_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."password_reset_tokens"
    ADD CONSTRAINT "password_reset_tokens_token_key" UNIQUE ("token");



ALTER TABLE ONLY "public"."rate_limits"
    ADD CONSTRAINT "rate_limits_identifier_endpoint_window_start_key" UNIQUE ("identifier", "endpoint", "window_start");



ALTER TABLE ONLY "public"."rate_limits"
    ADD CONSTRAINT "rate_limits_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."recent_searches"
    ADD CONSTRAINT "recent_searches_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."restaurant_analytics"
    ADD CONSTRAINT "restaurant_analytics_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."restaurant_analytics"
    ADD CONSTRAINT "restaurant_analytics_restaurant_id_date_key" UNIQUE ("restaurant_id", "date");



ALTER TABLE ONLY "public"."restaurant_gallery"
    ADD CONSTRAINT "restaurant_gallery_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."restaurant_images"
    ADD CONSTRAINT "restaurant_images_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."restaurant_ownership"
    ADD CONSTRAINT "restaurant_ownership_owner_id_restaurant_id_key" UNIQUE ("owner_id", "restaurant_id");



ALTER TABLE ONLY "public"."restaurant_ownership"
    ADD CONSTRAINT "restaurant_ownership_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."restaurant_social_links"
    ADD CONSTRAINT "restaurant_social_links_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."restaurant_social_links"
    ADD CONSTRAINT "restaurant_social_links_restaurant_id_platform_key" UNIQUE ("restaurant_id", "platform");



ALTER TABLE ONLY "public"."restaurant_suggestions"
    ADD CONSTRAINT "restaurant_suggestions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."restaurants"
    ADD CONSTRAINT "restaurants_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."restaurants"
    ADD CONSTRAINT "restaurants_slug_key" UNIQUE ("slug");



ALTER TABLE ONLY "public"."reviews"
    ADD CONSTRAINT "reviews_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."reviews"
    ADD CONSTRAINT "reviews_user_id_restaurant_id_key" UNIQUE ("user_id", "restaurant_id");



ALTER TABLE ONLY "public"."stripe_customers"
    ADD CONSTRAINT "stripe_customers_customer_id_key" UNIQUE ("customer_id");



ALTER TABLE ONLY "public"."stripe_customers"
    ADD CONSTRAINT "stripe_customers_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."stripe_customers"
    ADD CONSTRAINT "stripe_customers_user_id_key" UNIQUE ("user_id");



ALTER TABLE ONLY "public"."stripe_orders"
    ADD CONSTRAINT "stripe_orders_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."stripe_subscriptions"
    ADD CONSTRAINT "stripe_subscriptions_customer_id_key" UNIQUE ("customer_id");



ALTER TABLE ONLY "public"."stripe_subscriptions"
    ADD CONSTRAINT "stripe_subscriptions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."subscription_features"
    ADD CONSTRAINT "subscription_features_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."subscription_features"
    ADD CONSTRAINT "subscription_features_subscription_type_plan_tier_feature_k_key" UNIQUE ("subscription_type", "plan_tier", "feature_key");



ALTER TABLE ONLY "public"."subscriptions"
    ADD CONSTRAINT "subscriptions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."subscriptions"
    ADD CONSTRAINT "subscriptions_user_id_key" UNIQUE ("user_id");



ALTER TABLE ONLY "public"."usage_tracking"
    ADD CONSTRAINT "usage_tracking_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."usage_tracking"
    ADD CONSTRAINT "usage_tracking_user_id_feature_key_period_start_key" UNIQUE ("user_id", "feature_key", "period_start");



ALTER TABLE ONLY "public"."user_profiles"
    ADD CONSTRAINT "user_profiles_pkey" PRIMARY KEY ("id");



CREATE INDEX "idx_audit_logs_created" ON "public"."audit_logs" USING "btree" ("created_at" DESC);



CREATE INDEX "idx_audit_logs_table" ON "public"."audit_logs" USING "btree" ("table_name");



CREATE INDEX "idx_audit_logs_user" ON "public"."audit_logs" USING "btree" ("user_id");



CREATE INDEX "idx_blog_articles_author" ON "public"."blog_articles" USING "btree" ("author_id");



CREATE INDEX "idx_blog_articles_category" ON "public"."blog_articles" USING "btree" ("category");



CREATE INDEX "idx_blog_articles_featured" ON "public"."blog_articles" USING "btree" ("featured") WHERE ("featured" = true);



CREATE INDEX "idx_blog_articles_published" ON "public"."blog_articles" USING "btree" ("published", "published_at" DESC);



CREATE INDEX "idx_blog_articles_slug" ON "public"."blog_articles" USING "btree" ("slug");



CREATE INDEX "idx_city_requests_created_at" ON "public"."city_requests" USING "btree" ("created_at" DESC);



CREATE INDEX "idx_city_requests_status" ON "public"."city_requests" USING "btree" ("status");



CREATE INDEX "idx_city_requests_user_id" ON "public"."city_requests" USING "btree" ("user_id");



CREATE INDEX "idx_contact_rate_limits_identifier" ON "public"."contact_rate_limits" USING "btree" ("identifier");



CREATE INDEX "idx_contact_rate_limits_last_attempt" ON "public"."contact_rate_limits" USING "btree" ("last_attempt");



CREATE INDEX "idx_contact_submissions_created_at" ON "public"."contact_submissions" USING "btree" ("created_at" DESC);



CREATE INDEX "idx_contact_submissions_status" ON "public"."contact_submissions" USING "btree" ("status");



CREATE INDEX "idx_coupon_redemptions_coupon" ON "public"."coupon_redemptions" USING "btree" ("coupon_id");



CREATE INDEX "idx_coupon_redemptions_date" ON "public"."coupon_redemptions" USING "btree" ("redeemed_at");



CREATE INDEX "idx_coupons_active" ON "public"."coupons" USING "btree" ("active");



CREATE INDEX "idx_coupons_restaurant" ON "public"."coupons" USING "btree" ("restaurant_id");



CREATE INDEX "idx_coupons_valid_dates" ON "public"."coupons" USING "btree" ("valid_from", "valid_to");



CREATE INDEX "idx_earnings_date" ON "public"."local_hero_earnings" USING "btree" ("date" DESC);



CREATE INDEX "idx_earnings_local_hero" ON "public"."local_hero_earnings" USING "btree" ("local_hero_id", "date" DESC);



CREATE INDEX "idx_earnings_restaurant" ON "public"."local_hero_earnings" USING "btree" ("restaurant_id");



CREATE INDEX "idx_earnings_status" ON "public"."local_hero_earnings" USING "btree" ("local_hero_id", "status") WHERE ("status" = 'pending'::"text");



CREATE INDEX "idx_email_verification_tokens_expires_at" ON "public"."email_verification_tokens" USING "btree" ("expires_at");



CREATE INDEX "idx_email_verification_tokens_token" ON "public"."email_verification_tokens" USING "btree" ("token");



CREATE INDEX "idx_email_verification_tokens_user_id" ON "public"."email_verification_tokens" USING "btree" ("user_id");



CREATE INDEX "idx_favorites_restaurant_count" ON "public"."favorites" USING "btree" ("restaurant_id");



CREATE INDEX "idx_favorites_restaurant_id" ON "public"."favorites" USING "btree" ("restaurant_id");



CREATE INDEX "idx_favorites_user_created" ON "public"."favorites" USING "btree" ("user_id", "created_at" DESC);



CREATE INDEX "idx_favorites_user_id" ON "public"."favorites" USING "btree" ("user_id");



CREATE INDEX "idx_favorites_user_restaurant" ON "public"."favorites" USING "btree" ("user_id", "restaurant_id");



CREATE INDEX "idx_home_survey_responses_choice" ON "public"."home_survey_responses" USING "btree" ("choice");



CREATE INDEX "idx_home_survey_responses_created_at" ON "public"."home_survey_responses" USING "btree" ("created_at" DESC);



CREATE INDEX "idx_local_hero_active_city" ON "public"."local_hero_assignments" USING "btree" ("city_name", "is_active") WHERE ("is_active" = true);



CREATE INDEX "idx_local_hero_active_user" ON "public"."local_hero_assignments" USING "btree" ("user_id", "is_active") WHERE ("is_active" = true);



CREATE INDEX "idx_local_hero_applications_email" ON "public"."local_hero_applications" USING "btree" ("email");



CREATE UNIQUE INDEX "idx_local_hero_applications_email_pending" ON "public"."local_hero_applications" USING "btree" ("email") WHERE (("user_id" IS NULL) AND ("status" = 'pending'::"text"));



CREATE INDEX "idx_local_hero_applications_status" ON "public"."local_hero_applications" USING "btree" ("status");



CREATE INDEX "idx_local_hero_applications_submitted_at" ON "public"."local_hero_applications" USING "btree" ("submitted_at" DESC);



CREATE INDEX "idx_local_hero_applications_user_id" ON "public"."local_hero_applications" USING "btree" ("user_id");



CREATE INDEX "idx_local_hero_assignments_city" ON "public"."local_hero_assignments" USING "btree" ("city_name") WHERE ("is_active" = true);



CREATE INDEX "idx_local_hero_assignments_city_active" ON "public"."local_hero_assignments" USING "btree" ("city_name", "is_active") WHERE ("is_active" = true);



CREATE INDEX "idx_local_hero_assignments_user_city" ON "public"."local_hero_assignments" USING "btree" ("user_id", "city_name") WHERE ("is_active" = true);



CREATE INDEX "idx_local_hero_assignments_user_id" ON "public"."local_hero_assignments" USING "btree" ("user_id");



CREATE INDEX "idx_local_hero_user_city_active" ON "public"."local_hero_assignments" USING "btree" ("user_id", "city_name", "is_active") WHERE ("is_active" = true);



CREATE INDEX "idx_marketing_campaigns_active" ON "public"."marketing_campaigns" USING "btree" ("active");



CREATE INDEX "idx_marketing_campaigns_dates" ON "public"."marketing_campaigns" USING "btree" ("start_date", "end_date");



CREATE INDEX "idx_marketing_campaigns_restaurant" ON "public"."marketing_campaigns" USING "btree" ("restaurant_id");



CREATE INDEX "idx_newsletter_subscribers_email" ON "public"."newsletter_subscribers" USING "btree" ("email");



CREATE INDEX "idx_newsletter_subscribers_status" ON "public"."newsletter_subscribers" USING "btree" ("status");



CREATE INDEX "idx_notifications_created" ON "public"."notifications" USING "btree" ("created_at" DESC);



CREATE INDEX "idx_notifications_read" ON "public"."notifications" USING "btree" ("user_id", "read");



CREATE INDEX "idx_notifications_user" ON "public"."notifications" USING "btree" ("user_id");



CREATE INDEX "idx_notifications_user_all" ON "public"."notifications" USING "btree" ("user_id", "read", "created_at" DESC);



CREATE INDEX "idx_notifications_user_created" ON "public"."notifications" USING "btree" ("user_id", "created_at" DESC);



CREATE INDEX "idx_notifications_user_unread" ON "public"."notifications" USING "btree" ("user_id", "created_at" DESC) WHERE ("read" = false);



CREATE INDEX "idx_outseta_sync_log_status" ON "public"."outseta_sync_log" USING "btree" ("sync_status");



CREATE INDEX "idx_outseta_sync_log_user_id" ON "public"."outseta_sync_log" USING "btree" ("user_id");



CREATE INDEX "idx_password_reset_tokens_email" ON "public"."password_reset_tokens" USING "btree" ("email");



CREATE INDEX "idx_password_reset_tokens_expires_at" ON "public"."password_reset_tokens" USING "btree" ("expires_at");



CREATE INDEX "idx_password_reset_tokens_token" ON "public"."password_reset_tokens" USING "btree" ("token");



CREATE INDEX "idx_rate_limits_identifier" ON "public"."rate_limits" USING "btree" ("identifier");



CREATE INDEX "idx_rate_limits_window" ON "public"."rate_limits" USING "btree" ("window_start");



CREATE INDEX "idx_recent_searches_created_at" ON "public"."recent_searches" USING "btree" ("created_at");



CREATE INDEX "idx_recent_searches_session_id" ON "public"."recent_searches" USING "btree" ("session_id");



CREATE INDEX "idx_recent_searches_user_id" ON "public"."recent_searches" USING "btree" ("user_id");



CREATE INDEX "idx_restaurant_analytics_date" ON "public"."restaurant_analytics" USING "btree" ("date" DESC);



CREATE INDEX "idx_restaurant_analytics_restaurant" ON "public"."restaurant_analytics" USING "btree" ("restaurant_id");



CREATE INDEX "idx_restaurant_analytics_restaurant_date" ON "public"."restaurant_analytics" USING "btree" ("restaurant_id", "date" DESC);



CREATE INDEX "idx_restaurant_gallery_order" ON "public"."restaurant_gallery" USING "btree" ("restaurant_id", "display_order");



CREATE INDEX "idx_restaurant_gallery_restaurant" ON "public"."restaurant_gallery" USING "btree" ("restaurant_id");



CREATE INDEX "idx_restaurant_images_featured" ON "public"."restaurant_images" USING "btree" ("restaurant_id", "is_featured");



CREATE INDEX "idx_restaurant_images_order" ON "public"."restaurant_images" USING "btree" ("restaurant_id", "display_order");



CREATE INDEX "idx_restaurant_images_restaurant_id" ON "public"."restaurant_images" USING "btree" ("restaurant_id");



CREATE INDEX "idx_restaurant_ownership_owner" ON "public"."restaurant_ownership" USING "btree" ("owner_id");



CREATE INDEX "idx_restaurant_ownership_restaurant" ON "public"."restaurant_ownership" USING "btree" ("restaurant_id");



CREATE INDEX "idx_restaurant_ownership_verified" ON "public"."restaurant_ownership" USING "btree" ("owner_id", "restaurant_id") WHERE ("verified" = true);



CREATE INDEX "idx_restaurant_ownership_verified_lookup" ON "public"."restaurant_ownership" USING "btree" ("owner_id", "restaurant_id", "verified") WHERE ("verified" = true);



CREATE INDEX "idx_restaurant_social_links_restaurant" ON "public"."restaurant_social_links" USING "btree" ("restaurant_id");



CREATE INDEX "idx_restaurant_suggestions_created_at" ON "public"."restaurant_suggestions" USING "btree" ("created_at" DESC);



CREATE INDEX "idx_restaurant_suggestions_restaurant_id" ON "public"."restaurant_suggestions" USING "btree" ("restaurant_id");



CREATE INDEX "idx_restaurant_suggestions_status" ON "public"."restaurant_suggestions" USING "btree" ("status");



CREATE INDEX "idx_restaurant_suggestions_status_created" ON "public"."restaurant_suggestions" USING "btree" ("status", "created_at" DESC) WHERE ("status" = 'pending'::"text");



CREATE INDEX "idx_restaurant_suggestions_user_id" ON "public"."restaurant_suggestions" USING "btree" ("user_id");



CREATE INDEX "idx_restaurants_added_by_user_id" ON "public"."restaurants" USING "btree" ("added_by_user_id");



CREATE INDEX "idx_restaurants_amenities" ON "public"."restaurants" USING "btree" ("outdoor_seating", "wheelchair_access") WHERE ("visible" = true);



CREATE INDEX "idx_restaurants_city" ON "public"."restaurants" USING "btree" ("city");



CREATE INDEX "idx_restaurants_city_covering" ON "public"."restaurants" USING "btree" ("city", "rating" DESC) INCLUDE ("id", "name", "slug", "cuisine", "address", "image_url", "latitude", "longitude") WHERE ("visible" = true);



CREATE INDEX "idx_restaurants_city_cuisine_rating" ON "public"."restaurants" USING "btree" ("city", "cuisine", "rating" DESC) WHERE ("visible" = true);



CREATE INDEX "idx_restaurants_city_name_visible" ON "public"."restaurants" USING "btree" ("city", "name") WHERE ("visible" = true);



CREATE INDEX "idx_restaurants_city_visible" ON "public"."restaurants" USING "btree" ("city", "visible") WHERE ("visible" = true);



CREATE INDEX "idx_restaurants_city_visible_rating" ON "public"."restaurants" USING "btree" ("city", "visible", "rating" DESC) WHERE ("visible" = true);



CREATE INDEX "idx_restaurants_country" ON "public"."restaurants" USING "btree" ("country");



CREATE INDEX "idx_restaurants_cuisine" ON "public"."restaurants" USING "btree" ("cuisine");



CREATE INDEX "idx_restaurants_cuisine_covering" ON "public"."restaurants" USING "btree" ("cuisine", "rating" DESC) INCLUDE ("id", "name", "slug", "city", "address", "image_url") WHERE ("visible" = true);



CREATE INDEX "idx_restaurants_cuisine_rating" ON "public"."restaurants" USING "btree" ("cuisine", "rating" DESC NULLS LAST) WHERE ("visible" = true);



CREATE INDEX "idx_restaurants_cuisine_trgm" ON "public"."restaurants" USING "gin" ("lower"("cuisine") "public"."gin_trgm_ops");



CREATE INDEX "idx_restaurants_google_place_id" ON "public"."restaurants" USING "btree" ("google_place_id") WHERE ("google_place_id" IS NOT NULL);



CREATE INDEX "idx_restaurants_id_desc" ON "public"."restaurants" USING "btree" ("id" DESC);



CREATE INDEX "idx_restaurants_list_covering" ON "public"."restaurants" USING "btree" ("visible", "city", "cuisine", "rating" DESC) INCLUDE ("id", "name", "slug", "address", "latitude", "longitude", "image_url") WHERE ("visible" = true);



CREATE INDEX "idx_restaurants_location" ON "public"."restaurants" USING "btree" ("latitude", "longitude");



CREATE INDEX "idx_restaurants_location_gist" ON "public"."restaurants" USING "gist" ("public"."ll_to_earth"(("latitude")::double precision, ("longitude")::double precision)) WHERE (("latitude" IS NOT NULL) AND ("longitude" IS NOT NULL) AND ("visible" = true));



CREATE INDEX "idx_restaurants_name_trgm" ON "public"."restaurants" USING "gin" ("lower"("name") "public"."gin_trgm_ops") WHERE ("visible" = true);



CREATE INDEX "idx_restaurants_rating" ON "public"."restaurants" USING "btree" ("rating" DESC);



CREATE INDEX "idx_restaurants_rating_name" ON "public"."restaurants" USING "btree" ("rating" DESC NULLS LAST, "name");



CREATE INDEX "idx_restaurants_search_fts" ON "public"."restaurants" USING "gin" ("to_tsvector"('"english"'::"regconfig", ((((COALESCE("name", ''::"text") || ' '::"text") || COALESCE("description", ''::"text")) || ' '::"text") || COALESCE("cuisine", ''::"text")))) WHERE ("visible" = true);



CREATE INDEX "idx_restaurants_slug" ON "public"."restaurants" USING "btree" ("slug");



CREATE INDEX "idx_restaurants_visible" ON "public"."restaurants" USING "btree" ("visible");



CREATE INDEX "idx_restaurants_visible_rating_id" ON "public"."restaurants" USING "btree" ("visible", "rating" DESC, "id") WHERE ("visible" = true);



CREATE INDEX "idx_reviews_covering" ON "public"."reviews" USING "btree" ("restaurant_id", "created_at" DESC) INCLUDE ("id", "user_id", "liked", "rating", "comment");



CREATE INDEX "idx_reviews_created_at" ON "public"."reviews" USING "btree" ("created_at" DESC);



CREATE INDEX "idx_reviews_rating" ON "public"."reviews" USING "btree" ("rating");



CREATE INDEX "idx_reviews_restaurant_created" ON "public"."reviews" USING "btree" ("restaurant_id", "created_at" DESC);



CREATE INDEX "idx_reviews_restaurant_date" ON "public"."reviews" USING "btree" ("restaurant_id", "created_at" DESC);



CREATE INDEX "idx_reviews_restaurant_id" ON "public"."reviews" USING "btree" ("restaurant_id");



CREATE INDEX "idx_reviews_restaurant_liked" ON "public"."reviews" USING "btree" ("restaurant_id", "liked", "created_at" DESC) WHERE ("liked" = true);



CREATE INDEX "idx_reviews_user_created" ON "public"."reviews" USING "btree" ("user_id", "created_at" DESC);



CREATE INDEX "idx_reviews_user_date" ON "public"."reviews" USING "btree" ("user_id", "created_at" DESC);



CREATE INDEX "idx_reviews_user_id" ON "public"."reviews" USING "btree" ("user_id");



CREATE INDEX "idx_subscriptions_active" ON "public"."subscriptions" USING "btree" ("user_id", "status") WHERE ("status" = 'active'::"text");



CREATE INDEX "idx_subscriptions_expiring" ON "public"."subscriptions" USING "btree" ("current_period_end", "status") WHERE (("status" = 'active'::"text") AND ("current_period_end" IS NOT NULL));



CREATE INDEX "idx_subscriptions_status" ON "public"."subscriptions" USING "btree" ("status");



CREATE INDEX "idx_subscriptions_stripe_customer" ON "public"."subscriptions" USING "btree" ("stripe_customer_id");



CREATE INDEX "idx_subscriptions_user" ON "public"."subscriptions" USING "btree" ("user_id");



CREATE INDEX "idx_subscriptions_user_active" ON "public"."subscriptions" USING "btree" ("user_id", "status") WHERE ("status" = 'active'::"text");



CREATE INDEX "idx_subscriptions_user_status" ON "public"."subscriptions" USING "btree" ("user_id", "status");



CREATE INDEX "idx_suggestions_pending" ON "public"."restaurant_suggestions" USING "btree" ("status", "created_at" DESC) WHERE ("status" = 'pending'::"text");



CREATE INDEX "idx_suggestions_user" ON "public"."restaurant_suggestions" USING "btree" ("user_id", "status", "created_at" DESC);



CREATE INDEX "idx_user_profiles_email_lower" ON "public"."user_profiles" USING "btree" ("lower"("email"));



CREATE INDEX "idx_user_profiles_id" ON "public"."user_profiles" USING "btree" ("id");



CREATE INDEX "idx_user_profiles_id_role" ON "public"."user_profiles" USING "btree" ("id", "role");



CREATE INDEX "idx_user_profiles_role" ON "public"."user_profiles" USING "btree" ("role");



CREATE INDEX "restaurants_likes_count_idx" ON "public"."restaurants" USING "btree" ("likes_count");



CREATE INDEX "restaurants_name_idx" ON "public"."restaurants" USING "btree" ("name");



CREATE OR REPLACE TRIGGER "audit_restaurants" AFTER INSERT OR DELETE OR UPDATE ON "public"."restaurants" FOR EACH ROW EXECUTE FUNCTION "public"."audit_restaurant_changes"();



CREATE OR REPLACE TRIGGER "city_requests_updated_at" BEFORE UPDATE ON "public"."city_requests" FOR EACH ROW EXECUTE FUNCTION "public"."update_city_requests_updated_at"();



CREATE OR REPLACE TRIGGER "enforce_ownership_verification" BEFORE INSERT OR UPDATE ON "public"."restaurant_ownership" FOR EACH ROW EXECUTE FUNCTION "public"."prevent_auto_verified_ownership"();



CREATE OR REPLACE TRIGGER "ensure_single_featured_image" BEFORE INSERT OR UPDATE ON "public"."restaurant_images" FOR EACH ROW EXECUTE FUNCTION "public"."ensure_single_featured_image"();



CREATE OR REPLACE TRIGGER "on_review_delete" AFTER DELETE ON "public"."reviews" FOR EACH ROW EXECUTE FUNCTION "public"."update_restaurant_rating"();



CREATE OR REPLACE TRIGGER "on_review_insert" AFTER INSERT ON "public"."reviews" FOR EACH ROW EXECUTE FUNCTION "public"."update_restaurant_rating"();



CREATE OR REPLACE TRIGGER "on_review_update" AFTER UPDATE ON "public"."reviews" FOR EACH ROW EXECUTE FUNCTION "public"."update_restaurant_rating"();



CREATE OR REPLACE TRIGGER "on_user_profile_log_outseta_sync" AFTER INSERT ON "public"."user_profiles" FOR EACH ROW EXECUTE FUNCTION "public"."log_outseta_sync_attempt"();



CREATE OR REPLACE TRIGGER "sync_role_to_jwt_trigger" AFTER UPDATE ON "public"."user_profiles" FOR EACH ROW WHEN (("old"."role" IS DISTINCT FROM "new"."role")) EXECUTE FUNCTION "public"."sync_role_to_jwt"();



CREATE OR REPLACE TRIGGER "trigger_favorites_delete" AFTER DELETE ON "public"."favorites" FOR EACH ROW EXECUTE FUNCTION "public"."update_restaurant_likes_count"();



CREATE OR REPLACE TRIGGER "trigger_favorites_insert" AFTER INSERT ON "public"."favorites" FOR EACH ROW EXECUTE FUNCTION "public"."update_restaurant_likes_count"();



CREATE OR REPLACE TRIGGER "update_blog_articles_updated_at" BEFORE UPDATE ON "public"."blog_articles" FOR EACH ROW EXECUTE FUNCTION "public"."update_blog_articles_updated_at"();



CREATE OR REPLACE TRIGGER "update_contact_submissions_updated_at" BEFORE UPDATE ON "public"."contact_submissions" FOR EACH ROW EXECUTE FUNCTION "public"."update_contact_submissions_updated_at"();



CREATE OR REPLACE TRIGGER "update_restaurant_images_updated_at" BEFORE UPDATE ON "public"."restaurant_images" FOR EACH ROW EXECUTE FUNCTION "public"."update_restaurant_images_updated_at"();



CREATE OR REPLACE TRIGGER "user_profile_insert_sync_outseta_webhook" AFTER INSERT ON "public"."user_profiles" FOR EACH ROW EXECUTE FUNCTION "supabase_functions"."http_request"('https://bothvdppmqybygdfoqag.supabase.co/functions/v1/outseta-sync', 'POST', '{"Content-type":"application/json","Authorization":"Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImJvdGh2ZHBwbXF5YnlnZGZvcWFnIiwicm9sZSI6InNlcnZpY2Vfcm9sZSIsImlhdCI6MTc2MTA2NDQ5MSwiZXhwIjoyMDc2NjQwNDkxfQ.HbHbA_5693u0LNhiwrXoFRp24ACZFKQ3efX1I-v6Ps4"}', '{}', '10000');



ALTER TABLE ONLY "public"."audit_logs"
    ADD CONSTRAINT "audit_logs_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."user_profiles"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."blog_articles"
    ADD CONSTRAINT "blog_articles_author_id_fkey" FOREIGN KEY ("author_id") REFERENCES "public"."user_profiles"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."city_requests"
    ADD CONSTRAINT "city_requests_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."coupon_redemptions"
    ADD CONSTRAINT "coupon_redemptions_coupon_id_fkey" FOREIGN KEY ("coupon_id") REFERENCES "public"."coupons"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."coupons"
    ADD CONSTRAINT "coupons_restaurant_id_fkey" FOREIGN KEY ("restaurant_id") REFERENCES "public"."restaurants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."email_verification_tokens"
    ADD CONSTRAINT "email_verification_tokens_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."favorites"
    ADD CONSTRAINT "favorites_restaurant_id_fkey" FOREIGN KEY ("restaurant_id") REFERENCES "public"."restaurants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."favorites"
    ADD CONSTRAINT "favorites_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."user_profiles"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."home_survey_responses"
    ADD CONSTRAINT "home_survey_responses_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."local_hero_applications"
    ADD CONSTRAINT "local_hero_applications_reviewed_by_fkey" FOREIGN KEY ("reviewed_by") REFERENCES "public"."user_profiles"("id");



ALTER TABLE ONLY "public"."local_hero_applications"
    ADD CONSTRAINT "local_hero_applications_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."user_profiles"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."local_hero_assignments"
    ADD CONSTRAINT "local_hero_assignments_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."user_profiles"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."local_hero_earnings"
    ADD CONSTRAINT "local_hero_earnings_local_hero_id_fkey" FOREIGN KEY ("local_hero_id") REFERENCES "public"."user_profiles"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."local_hero_earnings"
    ADD CONSTRAINT "local_hero_earnings_restaurant_id_fkey" FOREIGN KEY ("restaurant_id") REFERENCES "public"."restaurants"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."marketing_campaigns"
    ADD CONSTRAINT "marketing_campaigns_restaurant_id_fkey" FOREIGN KEY ("restaurant_id") REFERENCES "public"."restaurants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."notifications"
    ADD CONSTRAINT "notifications_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."user_profiles"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."outseta_sync_log"
    ADD CONSTRAINT "outseta_sync_log_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."user_profiles"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."password_reset_tokens"
    ADD CONSTRAINT "password_reset_tokens_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."recent_searches"
    ADD CONSTRAINT "recent_searches_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."restaurant_analytics"
    ADD CONSTRAINT "restaurant_analytics_restaurant_id_fkey" FOREIGN KEY ("restaurant_id") REFERENCES "public"."restaurants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."restaurant_gallery"
    ADD CONSTRAINT "restaurant_gallery_restaurant_id_fkey" FOREIGN KEY ("restaurant_id") REFERENCES "public"."restaurants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."restaurant_images"
    ADD CONSTRAINT "restaurant_images_restaurant_id_fkey" FOREIGN KEY ("restaurant_id") REFERENCES "public"."restaurants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."restaurant_ownership"
    ADD CONSTRAINT "restaurant_ownership_owner_id_fkey" FOREIGN KEY ("owner_id") REFERENCES "public"."user_profiles"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."restaurant_ownership"
    ADD CONSTRAINT "restaurant_ownership_restaurant_id_fkey" FOREIGN KEY ("restaurant_id") REFERENCES "public"."restaurants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."restaurant_social_links"
    ADD CONSTRAINT "restaurant_social_links_restaurant_id_fkey" FOREIGN KEY ("restaurant_id") REFERENCES "public"."restaurants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."restaurant_suggestions"
    ADD CONSTRAINT "restaurant_suggestions_restaurant_id_fkey" FOREIGN KEY ("restaurant_id") REFERENCES "public"."restaurants"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."restaurant_suggestions"
    ADD CONSTRAINT "restaurant_suggestions_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."user_profiles"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."restaurants"
    ADD CONSTRAINT "restaurants_added_by_user_id_fkey" FOREIGN KEY ("added_by_user_id") REFERENCES "public"."user_profiles"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."reviews"
    ADD CONSTRAINT "reviews_restaurant_id_fkey" FOREIGN KEY ("restaurant_id") REFERENCES "public"."restaurants"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."reviews"
    ADD CONSTRAINT "reviews_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."user_profiles"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."stripe_customers"
    ADD CONSTRAINT "stripe_customers_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id");



ALTER TABLE ONLY "public"."subscriptions"
    ADD CONSTRAINT "subscriptions_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."user_profiles"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."usage_tracking"
    ADD CONSTRAINT "usage_tracking_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."user_profiles"
    ADD CONSTRAINT "user_profiles_id_fkey" FOREIGN KEY ("id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



CREATE POLICY "Admins and authors can update articles" ON "public"."blog_articles" FOR UPDATE TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND (("user_profiles"."role" = ANY (ARRAY['admin'::"text", 'local_hero'::"text"])) OR ("user_profiles"."id" = "blog_articles"."author_id")))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND (("user_profiles"."role" = ANY (ARRAY['admin'::"text", 'local_hero'::"text"])) OR ("user_profiles"."id" = "blog_articles"."author_id"))))));



CREATE POLICY "Admins and local heroes can delete restaurant images" ON "public"."restaurant_images" FOR DELETE TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = ANY (ARRAY['admin'::"text", 'local_hero'::"text"]))))));



CREATE POLICY "Admins and local heroes can insert articles" ON "public"."blog_articles" FOR INSERT TO "authenticated" WITH CHECK ((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = ANY (ARRAY['admin'::"text", 'local_hero'::"text"]))))));



CREATE POLICY "Admins and local heroes can update restaurant images" ON "public"."restaurant_images" FOR UPDATE TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = ANY (ARRAY['admin'::"text", 'local_hero'::"text"]))))));



CREATE POLICY "Admins and owners can insert analytics" ON "public"."restaurant_analytics" FOR INSERT TO "authenticated" WITH CHECK ((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = ANY (ARRAY['admin'::"text", 'owner'::"text"]))))));



CREATE POLICY "Admins and owners can insert restaurants" ON "public"."restaurants" FOR INSERT TO "authenticated" WITH CHECK (((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = 'admin'::"text")))) OR (EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = 'owner'::"text"))))));



CREATE POLICY "Admins and owners can update analytics" ON "public"."restaurant_analytics" FOR UPDATE TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = ANY (ARRAY['admin'::"text", 'owner'::"text"])))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = ANY (ARRAY['admin'::"text", 'owner'::"text"]))))));



CREATE POLICY "Admins and verified owners can update restaurants" ON "public"."restaurants" FOR UPDATE TO "authenticated" USING (((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = 'admin'::"text")))) OR (EXISTS ( SELECT 1
   FROM "public"."restaurant_ownership"
  WHERE (("restaurant_ownership"."restaurant_id" = "restaurants"."id") AND ("restaurant_ownership"."owner_id" = "auth"."uid"()) AND ("restaurant_ownership"."verified" = true)))))) WITH CHECK (((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = 'admin'::"text")))) OR (EXISTS ( SELECT 1
   FROM "public"."restaurant_ownership"
  WHERE (("restaurant_ownership"."restaurant_id" = "restaurants"."id") AND ("restaurant_ownership"."owner_id" = "auth"."uid"()) AND ("restaurant_ownership"."verified" = true))))));



CREATE POLICY "Admins can delete articles" ON "public"."blog_articles" FOR DELETE TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = 'admin'::"text")))));



CREATE POLICY "Admins can delete assignments using JWT" ON "public"."local_hero_assignments" FOR DELETE TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Admins can delete city requests" ON "public"."city_requests" FOR DELETE TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Admins can delete home survey responses" ON "public"."home_survey_responses" FOR DELETE TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Admins can insert assignments using JWT" ON "public"."local_hero_assignments" FOR INSERT TO "authenticated" WITH CHECK (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Admins can insert earnings" ON "public"."local_hero_earnings" FOR INSERT TO "authenticated" WITH CHECK ((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = 'admin'::"text")))));



CREATE POLICY "Admins can insert restaurants" ON "public"."restaurants" FOR INSERT TO "authenticated" WITH CHECK ((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = ( SELECT "auth"."uid"() AS "uid")) AND ("user_profiles"."role" = 'admin'::"text")))));



CREATE POLICY "Admins can manage assignments" ON "public"."local_hero_assignments" TO "authenticated" USING ((((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text") OR (EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = 'admin'::"text")))))) WITH CHECK ((((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text") OR (EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = 'admin'::"text"))))));



CREATE POLICY "Admins can update any user profile" ON "public"."user_profiles" FOR UPDATE TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text")) WITH CHECK (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Admins can update applications" ON "public"."local_hero_applications" FOR UPDATE TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text")) WITH CHECK (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Admins can update assignments using JWT" ON "public"."local_hero_assignments" FOR UPDATE TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text")) WITH CHECK (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Admins can update city requests" ON "public"."city_requests" FOR UPDATE TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text")) WITH CHECK (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Admins can update earnings" ON "public"."local_hero_earnings" FOR UPDATE TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text")) WITH CHECK (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Admins can update restaurants" ON "public"."restaurants" FOR UPDATE TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text")) WITH CHECK (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Admins can update submissions" ON "public"."contact_submissions" FOR UPDATE TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = 'admin'::"text"))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = 'admin'::"text")))));



CREATE POLICY "Admins can update suggestions" ON "public"."restaurant_suggestions" FOR UPDATE TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text")) WITH CHECK (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Admins can view all applications" ON "public"."local_hero_applications" FOR SELECT TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Admins can view all articles" ON "public"."blog_articles" FOR SELECT TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = 'admin'::"text")))));



CREATE POLICY "Admins can view all assignments using JWT" ON "public"."local_hero_assignments" FOR SELECT TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Admins can view all city requests" ON "public"."city_requests" FOR SELECT TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Admins can view all submissions" ON "public"."contact_submissions" FOR SELECT TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = 'admin'::"text")))));



CREATE POLICY "Admins can view all subscribers" ON "public"."newsletter_subscribers" FOR SELECT TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = 'admin'::"text")))));



CREATE POLICY "Admins can view all suggestions" ON "public"."restaurant_suggestions" FOR SELECT TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Admins can view all user profiles" ON "public"."user_profiles" FOR SELECT TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Admins can view home survey responses" ON "public"."home_survey_responses" FOR SELECT TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Admins can view sync logs" ON "public"."outseta_sync_log" FOR SELECT TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Anonymous users can insert applications" ON "public"."local_hero_applications" FOR INSERT TO "anon" WITH CHECK ((("user_id" IS NULL) AND ("email" IS NOT NULL) AND ("full_name" IS NOT NULL)));



CREATE POLICY "Anyone can check rate limits" ON "public"."contact_rate_limits" FOR SELECT USING (true);



CREATE POLICY "Anyone can insert rate limits" ON "public"."contact_rate_limits" FOR INSERT WITH CHECK (true);



CREATE POLICY "Anyone can resubscribe via upsert" ON "public"."newsletter_subscribers" FOR UPDATE USING (true) WITH CHECK (true);



CREATE POLICY "Anyone can submit city requests" ON "public"."city_requests" FOR INSERT TO "authenticated", "anon" WITH CHECK (true);



CREATE POLICY "Anyone can submit contact form" ON "public"."contact_submissions" FOR INSERT WITH CHECK (true);



CREATE POLICY "Anyone can submit home survey responses" ON "public"."home_survey_responses" FOR INSERT TO "authenticated", "anon" WITH CHECK (true);



CREATE POLICY "Anyone can subscribe to the newsletter" ON "public"."newsletter_subscribers" FOR INSERT WITH CHECK (true);



CREATE POLICY "Anyone can update rate limits" ON "public"."contact_rate_limits" FOR UPDATE USING (true) WITH CHECK (true);



CREATE POLICY "Anyone can view active coupons" ON "public"."coupons" FOR SELECT USING ((("active" = true) AND ("valid_from" <= "now"()) AND ("valid_to" >= "now"())));



CREATE POLICY "Anyone can view restaurant gallery images" ON "public"."restaurant_gallery" FOR SELECT USING (true);



CREATE POLICY "Anyone can view restaurant social links" ON "public"."restaurant_social_links" FOR SELECT USING (true);



CREATE POLICY "Anyone can view reviews" ON "public"."reviews" FOR SELECT USING (true);



CREATE POLICY "Anyone can view user profiles for blog authors" ON "public"."user_profiles" FOR SELECT USING (true);



CREATE POLICY "Authenticated users can claim restaurants" ON "public"."restaurant_ownership" FOR INSERT TO "authenticated" WITH CHECK ((( SELECT "auth"."uid"() AS "uid") = "owner_id"));



CREATE POLICY "Authenticated users can insert own application" ON "public"."local_hero_applications" FOR INSERT TO "authenticated" WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "Authenticated users can insert restaurant images" ON "public"."restaurant_images" FOR INSERT TO "authenticated" WITH CHECK (true);



CREATE POLICY "Authenticated users can insert reviews" ON "public"."reviews" FOR INSERT TO "authenticated" WITH CHECK ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Authenticated users can view all restaurants" ON "public"."restaurants" FOR SELECT TO "authenticated" USING (true);



CREATE POLICY "Local heroes can insert restaurants" ON "public"."restaurants" FOR INSERT TO "authenticated" WITH CHECK (((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = ( SELECT "auth"."uid"() AS "uid")) AND ("user_profiles"."role" = 'local_hero'::"text")))) AND (EXISTS ( SELECT 1
   FROM "public"."local_hero_assignments"
  WHERE (("local_hero_assignments"."user_id" = ( SELECT "auth"."uid"() AS "uid")) AND ("local_hero_assignments"."is_active" = true))))));



CREATE POLICY "Local heroes can update restaurants in their cities" ON "public"."restaurants" FOR UPDATE TO "authenticated" USING (((((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'local_hero'::"text") OR (EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = 'local_hero'::"text"))))) AND ((EXISTS ( SELECT 1
   FROM "public"."local_hero_assignments"
  WHERE (("local_hero_assignments"."user_id" = "auth"."uid"()) AND ("local_hero_assignments"."city_name" = "restaurants"."city") AND ("local_hero_assignments"."is_active" = true)))) OR (EXISTS ( SELECT 1
   FROM "public"."restaurant_ownership"
  WHERE (("restaurant_ownership"."owner_id" = "auth"."uid"()) AND ("restaurant_ownership"."restaurant_id" = "restaurants"."id") AND ("restaurant_ownership"."verified" = true))))))) WITH CHECK (((((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'local_hero'::"text") OR (EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = 'local_hero'::"text"))))) AND ((EXISTS ( SELECT 1
   FROM "public"."local_hero_assignments"
  WHERE (("local_hero_assignments"."user_id" = "auth"."uid"()) AND ("local_hero_assignments"."city_name" = "restaurants"."city") AND ("local_hero_assignments"."is_active" = true)))) OR (EXISTS ( SELECT 1
   FROM "public"."restaurant_ownership"
  WHERE (("restaurant_ownership"."owner_id" = "auth"."uid"()) AND ("restaurant_ownership"."restaurant_id" = "restaurants"."id") AND ("restaurant_ownership"."verified" = true)))))));



CREATE POLICY "Local heroes can update suggestions in their cities" ON "public"."restaurant_suggestions" FOR UPDATE TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."local_hero_assignments"
  WHERE (("local_hero_assignments"."user_id" = "auth"."uid"()) AND ("local_hero_assignments"."city_name" = "restaurant_suggestions"."city") AND ("local_hero_assignments"."is_active" = true))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM "public"."local_hero_assignments"
  WHERE (("local_hero_assignments"."user_id" = "auth"."uid"()) AND ("local_hero_assignments"."city_name" = "restaurant_suggestions"."city") AND ("local_hero_assignments"."is_active" = true)))));



CREATE POLICY "Local heroes can view own earnings" ON "public"."local_hero_earnings" FOR SELECT TO "authenticated" USING ((("local_hero_id" = "auth"."uid"()) OR ((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text")));



CREATE POLICY "Local heroes can view suggestions in their cities" ON "public"."restaurant_suggestions" FOR SELECT TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."local_hero_assignments"
  WHERE (("local_hero_assignments"."user_id" = "auth"."uid"()) AND ("local_hero_assignments"."city_name" = "restaurant_suggestions"."city") AND ("local_hero_assignments"."is_active" = true)))));



CREATE POLICY "Only admins and verified owners can delete restaurants" ON "public"."restaurants" FOR DELETE TO "authenticated" USING ((((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text") OR (EXISTS ( SELECT 1
   FROM "public"."restaurant_ownership"
  WHERE (("restaurant_ownership"."restaurant_id" = "restaurants"."id") AND ("restaurant_ownership"."owner_id" = "auth"."uid"()) AND ("restaurant_ownership"."verified" = true))))));



CREATE POLICY "Only admins can insert subscription features" ON "public"."subscription_features" FOR INSERT TO "authenticated" WITH CHECK ((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = ( SELECT "auth"."uid"() AS "uid")) AND ("user_profiles"."role" = 'admin'::"text")))));



CREATE POLICY "Only admins can manage rate limits" ON "public"."rate_limits" TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text")) WITH CHECK (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Only admins can update subscription features" ON "public"."subscription_features" FOR UPDATE TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text")) WITH CHECK (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Only admins can view audit logs" ON "public"."audit_logs" FOR SELECT TO "authenticated" USING (((("auth"."jwt"() -> 'app_metadata'::"text") ->> 'role'::"text") = 'admin'::"text"));



CREATE POLICY "Owners and admins can delete restaurants" ON "public"."restaurants" FOR DELETE TO "authenticated" USING (((EXISTS ( SELECT 1
   FROM "public"."user_profiles"
  WHERE (("user_profiles"."id" = "auth"."uid"()) AND ("user_profiles"."role" = 'admin'::"text")))) OR (EXISTS ( SELECT 1
   FROM "public"."restaurant_ownership"
  WHERE (("restaurant_ownership"."restaurant_id" = "restaurants"."id") AND ("restaurant_ownership"."owner_id" = "auth"."uid"()) AND ("restaurant_ownership"."verified" = true))))));



CREATE POLICY "Owners can manage their restaurant ownership" ON "public"."restaurant_ownership" TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "owner_id"));



CREATE POLICY "Owners can update their restaurants" ON "public"."restaurants" FOR UPDATE TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."restaurant_ownership"
  WHERE (("restaurant_ownership"."owner_id" = ( SELECT "auth"."uid"() AS "uid")) AND ("restaurant_ownership"."restaurant_id" = "restaurants"."id") AND ("restaurant_ownership"."verified" = true))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM "public"."restaurant_ownership"
  WHERE (("restaurant_ownership"."owner_id" = ( SELECT "auth"."uid"() AS "uid")) AND ("restaurant_ownership"."restaurant_id" = "restaurants"."id") AND ("restaurant_ownership"."verified" = true)))));



CREATE POLICY "Owners can view their restaurant ownership" ON "public"."restaurant_ownership" FOR SELECT TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "owner_id"));



CREATE POLICY "Public can view published articles" ON "public"."blog_articles" FOR SELECT USING (("published" = true));



CREATE POLICY "Public can view restaurant images" ON "public"."restaurant_images" FOR SELECT USING (true);



CREATE POLICY "Public can view subscription features" ON "public"."subscription_features" FOR SELECT USING (true);



CREATE POLICY "Public can view visible restaurants" ON "public"."restaurants" FOR SELECT USING (("visible" = true));



CREATE POLICY "Restaurant owners can manage their campaigns" ON "public"."marketing_campaigns" TO "authenticated" USING (("restaurant_id" IN ( SELECT "restaurant_ownership"."restaurant_id"
   FROM "public"."restaurant_ownership"
  WHERE ("restaurant_ownership"."owner_id" = ( SELECT "auth"."uid"() AS "uid")))));



CREATE POLICY "Restaurant owners can manage their coupons" ON "public"."coupons" TO "authenticated" USING (("restaurant_id" IN ( SELECT "restaurant_ownership"."restaurant_id"
   FROM "public"."restaurant_ownership"
  WHERE ("restaurant_ownership"."owner_id" = ( SELECT "auth"."uid"() AS "uid")))));



CREATE POLICY "Restaurant owners can manage their gallery" ON "public"."restaurant_gallery" TO "authenticated" USING (("restaurant_id" IN ( SELECT "restaurant_ownership"."restaurant_id"
   FROM "public"."restaurant_ownership"
  WHERE ("restaurant_ownership"."owner_id" = ( SELECT "auth"."uid"() AS "uid")))));



CREATE POLICY "Restaurant owners can manage their social links" ON "public"."restaurant_social_links" TO "authenticated" USING (("restaurant_id" IN ( SELECT "restaurant_ownership"."restaurant_id"
   FROM "public"."restaurant_ownership"
  WHERE ("restaurant_ownership"."owner_id" = ( SELECT "auth"."uid"() AS "uid")))));



CREATE POLICY "Restaurant owners can view their analytics" ON "public"."restaurant_analytics" FOR SELECT TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM "public"."restaurant_ownership"
  WHERE (("restaurant_ownership"."restaurant_id" = "restaurant_analytics"."restaurant_id") AND ("restaurant_ownership"."owner_id" = ( SELECT "auth"."uid"() AS "uid")) AND ("restaurant_ownership"."verified" = true)))));



CREATE POLICY "Restaurant owners can view their coupon redemptions" ON "public"."coupon_redemptions" FOR SELECT TO "authenticated" USING (("coupon_id" IN ( SELECT "c"."id"
   FROM ("public"."coupons" "c"
     JOIN "public"."restaurant_ownership" "ro" ON (("ro"."restaurant_id" = "c"."restaurant_id")))
  WHERE ("ro"."owner_id" = ( SELECT "auth"."uid"() AS "uid")))));



CREATE POLICY "Service role can insert user profiles" ON "public"."user_profiles" FOR INSERT TO "service_role" WITH CHECK (true);



CREATE POLICY "Service role can manage all assignments" ON "public"."local_hero_assignments" TO "service_role" USING (true) WITH CHECK (true);



CREATE POLICY "Service role can manage password reset tokens" ON "public"."password_reset_tokens" TO "service_role" USING (true) WITH CHECK (true);



CREATE POLICY "Service role can manage verification tokens" ON "public"."email_verification_tokens" TO "service_role" USING (true) WITH CHECK (true);



CREATE POLICY "Service role can select user profiles" ON "public"."user_profiles" FOR SELECT TO "service_role" USING (true);



CREATE POLICY "Service role can update user profiles" ON "public"."user_profiles" FOR UPDATE TO "service_role" USING (true) WITH CHECK (true);



CREATE POLICY "System can insert audit logs" ON "public"."audit_logs" FOR INSERT TO "authenticated" WITH CHECK (true);



CREATE POLICY "System can insert notifications" ON "public"."notifications" FOR INSERT TO "authenticated" WITH CHECK (true);



CREATE POLICY "Users can create suggestions" ON "public"."restaurant_suggestions" FOR INSERT TO "authenticated" WITH CHECK ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can delete own favorites" ON "public"."favorites" FOR DELETE TO "authenticated" USING (("user_id" = ( SELECT "auth"."uid"() AS "uid")));



CREATE POLICY "Users can delete own reviews" ON "public"."reviews" FOR DELETE TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can delete own searches" ON "public"."recent_searches" FOR DELETE USING (((("auth"."uid"() IS NOT NULL) AND ("user_id" = "auth"."uid"())) OR (("auth"."uid"() IS NULL) AND ("session_id" IS NOT NULL))));



CREATE POLICY "Users can insert own favorites" ON "public"."favorites" FOR INSERT TO "authenticated" WITH CHECK ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can insert own profile" ON "public"."user_profiles" FOR INSERT TO "authenticated" WITH CHECK ((( SELECT "auth"."uid"() AS "uid") = "id"));



CREATE POLICY "Users can insert own searches" ON "public"."recent_searches" FOR INSERT WITH CHECK (((("auth"."uid"() IS NOT NULL) AND ("user_id" = "auth"."uid"())) OR (("auth"."uid"() IS NULL) AND ("session_id" IS NOT NULL))));



CREATE POLICY "Users can insert own usage tracking" ON "public"."usage_tracking" FOR INSERT TO "authenticated" WITH CHECK ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can insert their own subscription" ON "public"."subscriptions" FOR INSERT TO "authenticated" WITH CHECK ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can read own searches" ON "public"."recent_searches" FOR SELECT USING (((("auth"."uid"() IS NOT NULL) AND ("user_id" = "auth"."uid"())) OR (("auth"."uid"() IS NULL) AND ("session_id" IS NOT NULL))));



CREATE POLICY "Users can update own profile" ON "public"."user_profiles" FOR UPDATE TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "id")) WITH CHECK ((( SELECT "auth"."uid"() AS "uid") = "id"));



CREATE POLICY "Users can update own reviews" ON "public"."reviews" FOR UPDATE TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "user_id")) WITH CHECK ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can update own usage tracking" ON "public"."usage_tracking" FOR UPDATE TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "user_id")) WITH CHECK ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can update their own notifications" ON "public"."notifications" FOR UPDATE TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "user_id")) WITH CHECK ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can update their own subscription" ON "public"."subscriptions" FOR UPDATE TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "user_id")) WITH CHECK ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can view own applications" ON "public"."local_hero_applications" FOR SELECT TO "authenticated" USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Users can view own favorites" ON "public"."favorites" FOR SELECT TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can view own profile" ON "public"."user_profiles" FOR SELECT TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "id"));



CREATE POLICY "Users can view own suggestions" ON "public"."restaurant_suggestions" FOR SELECT TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can view own usage tracking" ON "public"."usage_tracking" FOR SELECT TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can view their own assignments" ON "public"."local_hero_assignments" FOR SELECT TO "authenticated" USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Users can view their own customer data" ON "public"."stripe_customers" FOR SELECT TO "authenticated" USING ((("user_id" = ( SELECT "auth"."uid"() AS "uid")) AND ("deleted_at" IS NULL)));



CREATE POLICY "Users can view their own notifications" ON "public"."notifications" FOR SELECT TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can view their own order data" ON "public"."stripe_orders" FOR SELECT TO "authenticated" USING ((("customer_id" IN ( SELECT "stripe_customers"."customer_id"
   FROM "public"."stripe_customers"
  WHERE (("stripe_customers"."user_id" = ( SELECT "auth"."uid"() AS "uid")) AND ("stripe_customers"."deleted_at" IS NULL)))) AND ("deleted_at" IS NULL)));



CREATE POLICY "Users can view their own subscription" ON "public"."subscriptions" FOR SELECT TO "authenticated" USING ((( SELECT "auth"."uid"() AS "uid") = "user_id"));



CREATE POLICY "Users can view their own subscription data" ON "public"."stripe_subscriptions" FOR SELECT TO "authenticated" USING ((("customer_id" IN ( SELECT "stripe_customers"."customer_id"
   FROM "public"."stripe_customers"
  WHERE (("stripe_customers"."user_id" = ( SELECT "auth"."uid"() AS "uid")) AND ("stripe_customers"."deleted_at" IS NULL)))) AND ("deleted_at" IS NULL)));



ALTER TABLE "public"."audit_logs" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."blog_articles" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."city_requests" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."contact_rate_limits" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."contact_submissions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."coupon_redemptions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."coupons" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."email_verification_tokens" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."favorites" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."home_survey_responses" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."local_hero_applications" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."local_hero_assignments" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."local_hero_earnings" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."marketing_campaigns" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."newsletter_subscribers" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."notifications" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."outseta_sync_log" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."password_reset_tokens" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."rate_limits" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."recent_searches" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."restaurant_analytics" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."restaurant_gallery" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."restaurant_images" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."restaurant_ownership" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."restaurant_social_links" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."restaurant_suggestions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."restaurants" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."reviews" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."stripe_customers" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."stripe_orders" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."stripe_subscriptions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."subscription_features" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."subscriptions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."usage_tracking" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."user_profiles" ENABLE ROW LEVEL SECURITY;




ALTER PUBLICATION "supabase_realtime" OWNER TO "postgres";









GRANT USAGE ON SCHEMA "public" TO "postgres";
GRANT USAGE ON SCHEMA "public" TO "anon";
GRANT USAGE ON SCHEMA "public" TO "authenticated";
GRANT USAGE ON SCHEMA "public" TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_in"("cstring") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_in"("cstring") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_in"("cstring") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_in"("cstring") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_out"("public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_out"("public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_out"("public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_out"("public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_recv"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_recv"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_recv"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_recv"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_send"("public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_send"("public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_send"("public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_send"("public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_in"("cstring") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_in"("cstring") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_in"("cstring") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_in"("cstring") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_out"("public"."gtrgm") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_out"("public"."gtrgm") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_out"("public"."gtrgm") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_out"("public"."gtrgm") TO "service_role";


























































































































































































GRANT ALL ON FUNCTION "public"."admin_sync_all_roles_to_jwt"() TO "anon";
GRANT ALL ON FUNCTION "public"."admin_sync_all_roles_to_jwt"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."admin_sync_all_roles_to_jwt"() TO "service_role";



GRANT ALL ON FUNCTION "public"."admin_update_user_role"("target_user_id" "uuid", "new_role" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."admin_update_user_role"("target_user_id" "uuid", "new_role" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."admin_update_user_role"("target_user_id" "uuid", "new_role" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."audit_restaurant_changes"() TO "anon";
GRANT ALL ON FUNCTION "public"."audit_restaurant_changes"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."audit_restaurant_changes"() TO "service_role";



GRANT ALL ON FUNCTION "public"."calculate_distance"("lat1" numeric, "lng1" numeric, "lat2" numeric, "lng2" numeric) TO "anon";
GRANT ALL ON FUNCTION "public"."calculate_distance"("lat1" numeric, "lng1" numeric, "lat2" numeric, "lng2" numeric) TO "authenticated";
GRANT ALL ON FUNCTION "public"."calculate_distance"("lat1" numeric, "lng1" numeric, "lat2" numeric, "lng2" numeric) TO "service_role";



GRANT ALL ON FUNCTION "public"."check_contact_rate_limit"("p_identifier" "text", "p_max_attempts" integer, "p_window_hours" integer) TO "anon";
GRANT ALL ON FUNCTION "public"."check_contact_rate_limit"("p_identifier" "text", "p_max_attempts" integer, "p_window_hours" integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."check_contact_rate_limit"("p_identifier" "text", "p_max_attempts" integer, "p_window_hours" integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."cleanup_expired_password_reset_tokens"() TO "anon";
GRANT ALL ON FUNCTION "public"."cleanup_expired_password_reset_tokens"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."cleanup_expired_password_reset_tokens"() TO "service_role";



GRANT ALL ON FUNCTION "public"."cleanup_expired_verification_tokens"() TO "anon";
GRANT ALL ON FUNCTION "public"."cleanup_expired_verification_tokens"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."cleanup_expired_verification_tokens"() TO "service_role";



GRANT ALL ON FUNCTION "public"."cleanup_old_contact_rate_limits"() TO "anon";
GRANT ALL ON FUNCTION "public"."cleanup_old_contact_rate_limits"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."cleanup_old_contact_rate_limits"() TO "service_role";



GRANT ALL ON FUNCTION "public"."cleanup_old_contact_submissions"() TO "anon";
GRANT ALL ON FUNCTION "public"."cleanup_old_contact_submissions"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."cleanup_old_contact_submissions"() TO "service_role";



GRANT ALL ON FUNCTION "public"."cleanup_old_searches"() TO "anon";
GRANT ALL ON FUNCTION "public"."cleanup_old_searches"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."cleanup_old_searches"() TO "service_role";



GRANT ALL ON FUNCTION "public"."cube"(double precision[]) TO "postgres";
GRANT ALL ON FUNCTION "public"."cube"(double precision[]) TO "anon";
GRANT ALL ON FUNCTION "public"."cube"(double precision[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube"(double precision[]) TO "service_role";



GRANT ALL ON FUNCTION "public"."cube"(double precision) TO "postgres";
GRANT ALL ON FUNCTION "public"."cube"(double precision) TO "anon";
GRANT ALL ON FUNCTION "public"."cube"(double precision) TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube"(double precision) TO "service_role";



GRANT ALL ON FUNCTION "public"."cube"(double precision[], double precision[]) TO "postgres";
GRANT ALL ON FUNCTION "public"."cube"(double precision[], double precision[]) TO "anon";
GRANT ALL ON FUNCTION "public"."cube"(double precision[], double precision[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube"(double precision[], double precision[]) TO "service_role";



GRANT ALL ON FUNCTION "public"."cube"(double precision, double precision) TO "postgres";
GRANT ALL ON FUNCTION "public"."cube"(double precision, double precision) TO "anon";
GRANT ALL ON FUNCTION "public"."cube"(double precision, double precision) TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube"(double precision, double precision) TO "service_role";



GRANT ALL ON FUNCTION "public"."cube"("public"."cube", double precision) TO "postgres";
GRANT ALL ON FUNCTION "public"."cube"("public"."cube", double precision) TO "anon";
GRANT ALL ON FUNCTION "public"."cube"("public"."cube", double precision) TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube"("public"."cube", double precision) TO "service_role";



GRANT ALL ON FUNCTION "public"."cube"("public"."cube", double precision, double precision) TO "postgres";
GRANT ALL ON FUNCTION "public"."cube"("public"."cube", double precision, double precision) TO "anon";
GRANT ALL ON FUNCTION "public"."cube"("public"."cube", double precision, double precision) TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube"("public"."cube", double precision, double precision) TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_cmp"("public"."cube", "public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_cmp"("public"."cube", "public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_cmp"("public"."cube", "public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_cmp"("public"."cube", "public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_contained"("public"."cube", "public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_contained"("public"."cube", "public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_contained"("public"."cube", "public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_contained"("public"."cube", "public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_contains"("public"."cube", "public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_contains"("public"."cube", "public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_contains"("public"."cube", "public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_contains"("public"."cube", "public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_coord"("public"."cube", integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_coord"("public"."cube", integer) TO "anon";
GRANT ALL ON FUNCTION "public"."cube_coord"("public"."cube", integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_coord"("public"."cube", integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_coord_llur"("public"."cube", integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_coord_llur"("public"."cube", integer) TO "anon";
GRANT ALL ON FUNCTION "public"."cube_coord_llur"("public"."cube", integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_coord_llur"("public"."cube", integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_dim"("public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_dim"("public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_dim"("public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_dim"("public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_distance"("public"."cube", "public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_distance"("public"."cube", "public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_distance"("public"."cube", "public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_distance"("public"."cube", "public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_enlarge"("public"."cube", double precision, integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_enlarge"("public"."cube", double precision, integer) TO "anon";
GRANT ALL ON FUNCTION "public"."cube_enlarge"("public"."cube", double precision, integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_enlarge"("public"."cube", double precision, integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_eq"("public"."cube", "public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_eq"("public"."cube", "public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_eq"("public"."cube", "public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_eq"("public"."cube", "public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_ge"("public"."cube", "public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_ge"("public"."cube", "public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_ge"("public"."cube", "public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_ge"("public"."cube", "public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_gt"("public"."cube", "public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_gt"("public"."cube", "public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_gt"("public"."cube", "public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_gt"("public"."cube", "public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_inter"("public"."cube", "public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_inter"("public"."cube", "public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_inter"("public"."cube", "public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_inter"("public"."cube", "public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_is_point"("public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_is_point"("public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_is_point"("public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_is_point"("public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_le"("public"."cube", "public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_le"("public"."cube", "public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_le"("public"."cube", "public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_le"("public"."cube", "public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_ll_coord"("public"."cube", integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_ll_coord"("public"."cube", integer) TO "anon";
GRANT ALL ON FUNCTION "public"."cube_ll_coord"("public"."cube", integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_ll_coord"("public"."cube", integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_lt"("public"."cube", "public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_lt"("public"."cube", "public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_lt"("public"."cube", "public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_lt"("public"."cube", "public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_ne"("public"."cube", "public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_ne"("public"."cube", "public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_ne"("public"."cube", "public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_ne"("public"."cube", "public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_overlap"("public"."cube", "public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_overlap"("public"."cube", "public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_overlap"("public"."cube", "public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_overlap"("public"."cube", "public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_size"("public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_size"("public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_size"("public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_size"("public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_subset"("public"."cube", integer[]) TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_subset"("public"."cube", integer[]) TO "anon";
GRANT ALL ON FUNCTION "public"."cube_subset"("public"."cube", integer[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_subset"("public"."cube", integer[]) TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_union"("public"."cube", "public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_union"("public"."cube", "public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."cube_union"("public"."cube", "public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_union"("public"."cube", "public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."cube_ur_coord"("public"."cube", integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."cube_ur_coord"("public"."cube", integer) TO "anon";
GRANT ALL ON FUNCTION "public"."cube_ur_coord"("public"."cube", integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."cube_ur_coord"("public"."cube", integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."debug_local_hero_permissions"("check_user_id" "uuid", "check_restaurant_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."debug_local_hero_permissions"("check_user_id" "uuid", "check_restaurant_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."debug_local_hero_permissions"("check_user_id" "uuid", "check_restaurant_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."decrement_likes"("restaurant_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."decrement_likes"("restaurant_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."decrement_likes"("restaurant_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."distance_chebyshev"("public"."cube", "public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."distance_chebyshev"("public"."cube", "public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."distance_chebyshev"("public"."cube", "public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."distance_chebyshev"("public"."cube", "public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."distance_taxicab"("public"."cube", "public"."cube") TO "postgres";
GRANT ALL ON FUNCTION "public"."distance_taxicab"("public"."cube", "public"."cube") TO "anon";
GRANT ALL ON FUNCTION "public"."distance_taxicab"("public"."cube", "public"."cube") TO "authenticated";
GRANT ALL ON FUNCTION "public"."distance_taxicab"("public"."cube", "public"."cube") TO "service_role";



GRANT ALL ON FUNCTION "public"."earth"() TO "postgres";
GRANT ALL ON FUNCTION "public"."earth"() TO "anon";
GRANT ALL ON FUNCTION "public"."earth"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."earth"() TO "service_role";



GRANT ALL ON FUNCTION "public"."gc_to_sec"(double precision) TO "postgres";
GRANT ALL ON FUNCTION "public"."gc_to_sec"(double precision) TO "anon";
GRANT ALL ON FUNCTION "public"."gc_to_sec"(double precision) TO "authenticated";
GRANT ALL ON FUNCTION "public"."gc_to_sec"(double precision) TO "service_role";



GRANT ALL ON FUNCTION "public"."earth_box"("public"."earth", double precision) TO "postgres";
GRANT ALL ON FUNCTION "public"."earth_box"("public"."earth", double precision) TO "anon";
GRANT ALL ON FUNCTION "public"."earth_box"("public"."earth", double precision) TO "authenticated";
GRANT ALL ON FUNCTION "public"."earth_box"("public"."earth", double precision) TO "service_role";



GRANT ALL ON FUNCTION "public"."sec_to_gc"(double precision) TO "postgres";
GRANT ALL ON FUNCTION "public"."sec_to_gc"(double precision) TO "anon";
GRANT ALL ON FUNCTION "public"."sec_to_gc"(double precision) TO "authenticated";
GRANT ALL ON FUNCTION "public"."sec_to_gc"(double precision) TO "service_role";



GRANT ALL ON FUNCTION "public"."earth_distance"("public"."earth", "public"."earth") TO "postgres";
GRANT ALL ON FUNCTION "public"."earth_distance"("public"."earth", "public"."earth") TO "anon";
GRANT ALL ON FUNCTION "public"."earth_distance"("public"."earth", "public"."earth") TO "authenticated";
GRANT ALL ON FUNCTION "public"."earth_distance"("public"."earth", "public"."earth") TO "service_role";



GRANT ALL ON FUNCTION "public"."ensure_single_featured_image"() TO "anon";
GRANT ALL ON FUNCTION "public"."ensure_single_featured_image"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."ensure_single_featured_image"() TO "service_role";



GRANT ALL ON FUNCTION "public"."g_cube_consistent"("internal", "public"."cube", smallint, "oid", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."g_cube_consistent"("internal", "public"."cube", smallint, "oid", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."g_cube_consistent"("internal", "public"."cube", smallint, "oid", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."g_cube_consistent"("internal", "public"."cube", smallint, "oid", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."g_cube_distance"("internal", "public"."cube", smallint, "oid", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."g_cube_distance"("internal", "public"."cube", smallint, "oid", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."g_cube_distance"("internal", "public"."cube", smallint, "oid", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."g_cube_distance"("internal", "public"."cube", smallint, "oid", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."g_cube_penalty"("internal", "internal", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."g_cube_penalty"("internal", "internal", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."g_cube_penalty"("internal", "internal", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."g_cube_penalty"("internal", "internal", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."g_cube_picksplit"("internal", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."g_cube_picksplit"("internal", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."g_cube_picksplit"("internal", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."g_cube_picksplit"("internal", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."g_cube_same"("public"."cube", "public"."cube", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."g_cube_same"("public"."cube", "public"."cube", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."g_cube_same"("public"."cube", "public"."cube", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."g_cube_same"("public"."cube", "public"."cube", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."g_cube_union"("internal", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."g_cube_union"("internal", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."g_cube_union"("internal", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."g_cube_union"("internal", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."geo_distance"("point", "point") TO "postgres";
GRANT ALL ON FUNCTION "public"."geo_distance"("point", "point") TO "anon";
GRANT ALL ON FUNCTION "public"."geo_distance"("point", "point") TO "authenticated";
GRANT ALL ON FUNCTION "public"."geo_distance"("point", "point") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_nearby_baby_change_restaurants"("user_lat" numeric, "user_lng" numeric, "radius_km" integer) TO "anon";
GRANT ALL ON FUNCTION "public"."get_nearby_baby_change_restaurants"("user_lat" numeric, "user_lng" numeric, "radius_km" integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_nearby_baby_change_restaurants"("user_lat" numeric, "user_lng" numeric, "radius_km" integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."get_nearby_restaurants"("user_lat" numeric, "user_lng" numeric, "radius_km" integer, "filter_column" "text", "filter_value" boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."get_nearby_restaurants"("user_lat" numeric, "user_lng" numeric, "radius_km" integer, "filter_column" "text", "filter_value" boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_nearby_restaurants"("user_lat" numeric, "user_lng" numeric, "radius_km" integer, "filter_column" "text", "filter_value" boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."get_user_subscription_plan"("user_uuid" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."get_user_subscription_plan"("user_uuid" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_user_subscription_plan"("user_uuid" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."gin_extract_query_trgm"("text", "internal", smallint, "internal", "internal", "internal", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gin_extract_query_trgm"("text", "internal", smallint, "internal", "internal", "internal", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gin_extract_query_trgm"("text", "internal", smallint, "internal", "internal", "internal", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gin_extract_query_trgm"("text", "internal", smallint, "internal", "internal", "internal", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gin_extract_value_trgm"("text", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gin_extract_value_trgm"("text", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gin_extract_value_trgm"("text", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gin_extract_value_trgm"("text", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gin_trgm_consistent"("internal", smallint, "text", integer, "internal", "internal", "internal", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gin_trgm_consistent"("internal", smallint, "text", integer, "internal", "internal", "internal", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gin_trgm_consistent"("internal", smallint, "text", integer, "internal", "internal", "internal", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gin_trgm_consistent"("internal", smallint, "text", integer, "internal", "internal", "internal", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gin_trgm_triconsistent"("internal", smallint, "text", integer, "internal", "internal", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gin_trgm_triconsistent"("internal", smallint, "text", integer, "internal", "internal", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gin_trgm_triconsistent"("internal", smallint, "text", integer, "internal", "internal", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gin_trgm_triconsistent"("internal", smallint, "text", integer, "internal", "internal", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_compress"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_compress"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_compress"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_compress"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_consistent"("internal", "text", smallint, "oid", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_consistent"("internal", "text", smallint, "oid", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_consistent"("internal", "text", smallint, "oid", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_consistent"("internal", "text", smallint, "oid", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_decompress"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_decompress"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_decompress"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_decompress"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_distance"("internal", "text", smallint, "oid", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_distance"("internal", "text", smallint, "oid", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_distance"("internal", "text", smallint, "oid", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_distance"("internal", "text", smallint, "oid", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_options"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_options"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_options"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_options"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_penalty"("internal", "internal", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_penalty"("internal", "internal", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_penalty"("internal", "internal", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_penalty"("internal", "internal", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_picksplit"("internal", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_picksplit"("internal", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_picksplit"("internal", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_picksplit"("internal", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_same"("public"."gtrgm", "public"."gtrgm", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_same"("public"."gtrgm", "public"."gtrgm", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_same"("public"."gtrgm", "public"."gtrgm", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_same"("public"."gtrgm", "public"."gtrgm", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."gtrgm_union"("internal", "internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."gtrgm_union"("internal", "internal") TO "anon";
GRANT ALL ON FUNCTION "public"."gtrgm_union"("internal", "internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."gtrgm_union"("internal", "internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."handle_new_user"() TO "anon";
GRANT ALL ON FUNCTION "public"."handle_new_user"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."handle_new_user"() TO "service_role";



GRANT ALL ON FUNCTION "public"."increment_coupon_usage"("coupon_uuid" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."increment_coupon_usage"("coupon_uuid" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."increment_coupon_usage"("coupon_uuid" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."increment_likes"("restaurant_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."increment_likes"("restaurant_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."increment_likes"("restaurant_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."is_admin"() TO "anon";
GRANT ALL ON FUNCTION "public"."is_admin"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."is_admin"() TO "service_role";



GRANT ALL ON FUNCTION "public"."is_restaurant_owner"("user_uuid" "uuid", "restaurant_uuid" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."is_restaurant_owner"("user_uuid" "uuid", "restaurant_uuid" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."is_restaurant_owner"("user_uuid" "uuid", "restaurant_uuid" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."latitude"("public"."earth") TO "postgres";
GRANT ALL ON FUNCTION "public"."latitude"("public"."earth") TO "anon";
GRANT ALL ON FUNCTION "public"."latitude"("public"."earth") TO "authenticated";
GRANT ALL ON FUNCTION "public"."latitude"("public"."earth") TO "service_role";



GRANT ALL ON FUNCTION "public"."ll_to_earth"(double precision, double precision) TO "postgres";
GRANT ALL ON FUNCTION "public"."ll_to_earth"(double precision, double precision) TO "anon";
GRANT ALL ON FUNCTION "public"."ll_to_earth"(double precision, double precision) TO "authenticated";
GRANT ALL ON FUNCTION "public"."ll_to_earth"(double precision, double precision) TO "service_role";



GRANT ALL ON FUNCTION "public"."log_outseta_sync_attempt"() TO "anon";
GRANT ALL ON FUNCTION "public"."log_outseta_sync_attempt"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."log_outseta_sync_attempt"() TO "service_role";



GRANT ALL ON FUNCTION "public"."longitude"("public"."earth") TO "postgres";
GRANT ALL ON FUNCTION "public"."longitude"("public"."earth") TO "anon";
GRANT ALL ON FUNCTION "public"."longitude"("public"."earth") TO "authenticated";
GRANT ALL ON FUNCTION "public"."longitude"("public"."earth") TO "service_role";



GRANT ALL ON FUNCTION "public"."prevent_auto_verified_ownership"() TO "anon";
GRANT ALL ON FUNCTION "public"."prevent_auto_verified_ownership"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."prevent_auto_verified_ownership"() TO "service_role";



GRANT ALL ON FUNCTION "public"."set_limit"(real) TO "postgres";
GRANT ALL ON FUNCTION "public"."set_limit"(real) TO "anon";
GRANT ALL ON FUNCTION "public"."set_limit"(real) TO "authenticated";
GRANT ALL ON FUNCTION "public"."set_limit"(real) TO "service_role";



GRANT ALL ON FUNCTION "public"."show_limit"() TO "postgres";
GRANT ALL ON FUNCTION "public"."show_limit"() TO "anon";
GRANT ALL ON FUNCTION "public"."show_limit"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."show_limit"() TO "service_role";



GRANT ALL ON FUNCTION "public"."show_trgm"("text") TO "postgres";
GRANT ALL ON FUNCTION "public"."show_trgm"("text") TO "anon";
GRANT ALL ON FUNCTION "public"."show_trgm"("text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."show_trgm"("text") TO "service_role";



GRANT ALL ON FUNCTION "public"."similarity"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."similarity"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."similarity"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."similarity"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."similarity_dist"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."similarity_dist"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."similarity_dist"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."similarity_dist"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."similarity_op"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."similarity_op"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."similarity_op"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."similarity_op"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."strict_word_similarity"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."strict_word_similarity"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."strict_word_similarity"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."strict_word_similarity"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."strict_word_similarity_commutator_op"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_commutator_op"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_commutator_op"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_commutator_op"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."strict_word_similarity_dist_commutator_op"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_dist_commutator_op"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_dist_commutator_op"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_dist_commutator_op"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."strict_word_similarity_dist_op"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_dist_op"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_dist_op"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_dist_op"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."strict_word_similarity_op"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_op"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_op"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."strict_word_similarity_op"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."sync_role_to_jwt"() TO "anon";
GRANT ALL ON FUNCTION "public"."sync_role_to_jwt"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."sync_role_to_jwt"() TO "service_role";



GRANT ALL ON FUNCTION "public"."sync_user_to_outseta_unusedbackup"() TO "anon";
GRANT ALL ON FUNCTION "public"."sync_user_to_outseta_unusedbackup"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."sync_user_to_outseta_unusedbackup"() TO "service_role";



GRANT ALL ON FUNCTION "public"."update_blog_articles_updated_at"() TO "anon";
GRANT ALL ON FUNCTION "public"."update_blog_articles_updated_at"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."update_blog_articles_updated_at"() TO "service_role";



GRANT ALL ON FUNCTION "public"."update_city_requests_updated_at"() TO "anon";
GRANT ALL ON FUNCTION "public"."update_city_requests_updated_at"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."update_city_requests_updated_at"() TO "service_role";



GRANT ALL ON FUNCTION "public"."update_contact_submissions_updated_at"() TO "anon";
GRANT ALL ON FUNCTION "public"."update_contact_submissions_updated_at"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."update_contact_submissions_updated_at"() TO "service_role";



GRANT ALL ON FUNCTION "public"."update_restaurant_images_updated_at"() TO "anon";
GRANT ALL ON FUNCTION "public"."update_restaurant_images_updated_at"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."update_restaurant_images_updated_at"() TO "service_role";



GRANT ALL ON FUNCTION "public"."update_restaurant_likes_count"() TO "anon";
GRANT ALL ON FUNCTION "public"."update_restaurant_likes_count"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."update_restaurant_likes_count"() TO "service_role";



GRANT ALL ON FUNCTION "public"."update_restaurant_rating"() TO "anon";
GRANT ALL ON FUNCTION "public"."update_restaurant_rating"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."update_restaurant_rating"() TO "service_role";



GRANT ALL ON FUNCTION "public"."verify_restaurant_ownership"("restaurant_uuid" "uuid", "user_uuid" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."verify_restaurant_ownership"("restaurant_uuid" "uuid", "user_uuid" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."verify_restaurant_ownership"("restaurant_uuid" "uuid", "user_uuid" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."word_similarity"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."word_similarity"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."word_similarity"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."word_similarity"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."word_similarity_commutator_op"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."word_similarity_commutator_op"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."word_similarity_commutator_op"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."word_similarity_commutator_op"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."word_similarity_dist_commutator_op"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."word_similarity_dist_commutator_op"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."word_similarity_dist_commutator_op"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."word_similarity_dist_commutator_op"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."word_similarity_dist_op"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."word_similarity_dist_op"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."word_similarity_dist_op"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."word_similarity_dist_op"("text", "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."word_similarity_op"("text", "text") TO "postgres";
GRANT ALL ON FUNCTION "public"."word_similarity_op"("text", "text") TO "anon";
GRANT ALL ON FUNCTION "public"."word_similarity_op"("text", "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."word_similarity_op"("text", "text") TO "service_role";
























GRANT ALL ON TABLE "public"."audit_logs" TO "anon";
GRANT ALL ON TABLE "public"."audit_logs" TO "authenticated";
GRANT ALL ON TABLE "public"."audit_logs" TO "service_role";



GRANT ALL ON TABLE "public"."blog_articles" TO "anon";
GRANT ALL ON TABLE "public"."blog_articles" TO "authenticated";
GRANT ALL ON TABLE "public"."blog_articles" TO "service_role";



GRANT ALL ON TABLE "public"."city_requests" TO "anon";
GRANT ALL ON TABLE "public"."city_requests" TO "authenticated";
GRANT ALL ON TABLE "public"."city_requests" TO "service_role";



GRANT ALL ON TABLE "public"."contact_rate_limits" TO "anon";
GRANT ALL ON TABLE "public"."contact_rate_limits" TO "authenticated";
GRANT ALL ON TABLE "public"."contact_rate_limits" TO "service_role";



GRANT ALL ON TABLE "public"."contact_submissions" TO "anon";
GRANT ALL ON TABLE "public"."contact_submissions" TO "authenticated";
GRANT ALL ON TABLE "public"."contact_submissions" TO "service_role";



GRANT ALL ON TABLE "public"."coupon_redemptions" TO "anon";
GRANT ALL ON TABLE "public"."coupon_redemptions" TO "authenticated";
GRANT ALL ON TABLE "public"."coupon_redemptions" TO "service_role";



GRANT ALL ON TABLE "public"."coupons" TO "anon";
GRANT ALL ON TABLE "public"."coupons" TO "authenticated";
GRANT ALL ON TABLE "public"."coupons" TO "service_role";



GRANT ALL ON TABLE "public"."email_verification_tokens" TO "anon";
GRANT ALL ON TABLE "public"."email_verification_tokens" TO "authenticated";
GRANT ALL ON TABLE "public"."email_verification_tokens" TO "service_role";



GRANT ALL ON TABLE "public"."favorites" TO "anon";
GRANT ALL ON TABLE "public"."favorites" TO "authenticated";
GRANT ALL ON TABLE "public"."favorites" TO "service_role";



GRANT ALL ON TABLE "public"."home_survey_responses" TO "anon";
GRANT ALL ON TABLE "public"."home_survey_responses" TO "authenticated";
GRANT ALL ON TABLE "public"."home_survey_responses" TO "service_role";



GRANT ALL ON TABLE "public"."local_hero_applications" TO "anon";
GRANT ALL ON TABLE "public"."local_hero_applications" TO "authenticated";
GRANT ALL ON TABLE "public"."local_hero_applications" TO "service_role";



GRANT ALL ON TABLE "public"."local_hero_assignments" TO "anon";
GRANT ALL ON TABLE "public"."local_hero_assignments" TO "authenticated";
GRANT ALL ON TABLE "public"."local_hero_assignments" TO "service_role";



GRANT ALL ON TABLE "public"."local_hero_earnings" TO "anon";
GRANT ALL ON TABLE "public"."local_hero_earnings" TO "authenticated";
GRANT ALL ON TABLE "public"."local_hero_earnings" TO "service_role";



GRANT ALL ON TABLE "public"."marketing_campaigns" TO "anon";
GRANT ALL ON TABLE "public"."marketing_campaigns" TO "authenticated";
GRANT ALL ON TABLE "public"."marketing_campaigns" TO "service_role";



GRANT ALL ON TABLE "public"."newsletter_subscribers" TO "anon";
GRANT ALL ON TABLE "public"."newsletter_subscribers" TO "authenticated";
GRANT ALL ON TABLE "public"."newsletter_subscribers" TO "service_role";



GRANT ALL ON TABLE "public"."notifications" TO "anon";
GRANT ALL ON TABLE "public"."notifications" TO "authenticated";
GRANT ALL ON TABLE "public"."notifications" TO "service_role";



GRANT ALL ON TABLE "public"."outseta_sync_log" TO "anon";
GRANT ALL ON TABLE "public"."outseta_sync_log" TO "authenticated";
GRANT ALL ON TABLE "public"."outseta_sync_log" TO "service_role";



GRANT ALL ON TABLE "public"."password_reset_tokens" TO "anon";
GRANT ALL ON TABLE "public"."password_reset_tokens" TO "authenticated";
GRANT ALL ON TABLE "public"."password_reset_tokens" TO "service_role";



GRANT ALL ON TABLE "public"."rate_limits" TO "anon";
GRANT ALL ON TABLE "public"."rate_limits" TO "authenticated";
GRANT ALL ON TABLE "public"."rate_limits" TO "service_role";



GRANT ALL ON TABLE "public"."recent_searches" TO "anon";
GRANT ALL ON TABLE "public"."recent_searches" TO "authenticated";
GRANT ALL ON TABLE "public"."recent_searches" TO "service_role";



GRANT ALL ON TABLE "public"."restaurant_analytics" TO "anon";
GRANT ALL ON TABLE "public"."restaurant_analytics" TO "authenticated";
GRANT ALL ON TABLE "public"."restaurant_analytics" TO "service_role";



GRANT ALL ON TABLE "public"."restaurant_gallery" TO "anon";
GRANT ALL ON TABLE "public"."restaurant_gallery" TO "authenticated";
GRANT ALL ON TABLE "public"."restaurant_gallery" TO "service_role";



GRANT ALL ON TABLE "public"."restaurant_images" TO "anon";
GRANT ALL ON TABLE "public"."restaurant_images" TO "authenticated";
GRANT ALL ON TABLE "public"."restaurant_images" TO "service_role";



GRANT ALL ON TABLE "public"."restaurant_ownership" TO "anon";
GRANT ALL ON TABLE "public"."restaurant_ownership" TO "authenticated";
GRANT ALL ON TABLE "public"."restaurant_ownership" TO "service_role";



GRANT ALL ON TABLE "public"."restaurant_social_links" TO "anon";
GRANT ALL ON TABLE "public"."restaurant_social_links" TO "authenticated";
GRANT ALL ON TABLE "public"."restaurant_social_links" TO "service_role";



GRANT ALL ON TABLE "public"."restaurant_suggestions" TO "anon";
GRANT ALL ON TABLE "public"."restaurant_suggestions" TO "authenticated";
GRANT ALL ON TABLE "public"."restaurant_suggestions" TO "service_role";



GRANT ALL ON TABLE "public"."restaurants" TO "anon";
GRANT ALL ON TABLE "public"."restaurants" TO "authenticated";
GRANT ALL ON TABLE "public"."restaurants" TO "service_role";



GRANT ALL ON TABLE "public"."reviews" TO "anon";
GRANT ALL ON TABLE "public"."reviews" TO "authenticated";
GRANT ALL ON TABLE "public"."reviews" TO "service_role";



GRANT ALL ON TABLE "public"."stripe_customers" TO "anon";
GRANT ALL ON TABLE "public"."stripe_customers" TO "authenticated";
GRANT ALL ON TABLE "public"."stripe_customers" TO "service_role";



GRANT ALL ON SEQUENCE "public"."stripe_customers_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."stripe_customers_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."stripe_customers_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."stripe_orders" TO "anon";
GRANT ALL ON TABLE "public"."stripe_orders" TO "authenticated";
GRANT ALL ON TABLE "public"."stripe_orders" TO "service_role";



GRANT ALL ON SEQUENCE "public"."stripe_orders_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."stripe_orders_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."stripe_orders_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."stripe_subscriptions" TO "anon";
GRANT ALL ON TABLE "public"."stripe_subscriptions" TO "authenticated";
GRANT ALL ON TABLE "public"."stripe_subscriptions" TO "service_role";



GRANT ALL ON SEQUENCE "public"."stripe_subscriptions_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."stripe_subscriptions_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."stripe_subscriptions_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."stripe_user_orders" TO "anon";
GRANT ALL ON TABLE "public"."stripe_user_orders" TO "authenticated";
GRANT ALL ON TABLE "public"."stripe_user_orders" TO "service_role";



GRANT ALL ON TABLE "public"."stripe_user_subscriptions" TO "anon";
GRANT ALL ON TABLE "public"."stripe_user_subscriptions" TO "authenticated";
GRANT ALL ON TABLE "public"."stripe_user_subscriptions" TO "service_role";



GRANT ALL ON TABLE "public"."subscription_features" TO "anon";
GRANT ALL ON TABLE "public"."subscription_features" TO "authenticated";
GRANT ALL ON TABLE "public"."subscription_features" TO "service_role";



GRANT ALL ON TABLE "public"."subscriptions" TO "anon";
GRANT ALL ON TABLE "public"."subscriptions" TO "authenticated";
GRANT ALL ON TABLE "public"."subscriptions" TO "service_role";



GRANT ALL ON TABLE "public"."usage_tracking" TO "anon";
GRANT ALL ON TABLE "public"."usage_tracking" TO "authenticated";
GRANT ALL ON TABLE "public"."usage_tracking" TO "service_role";



GRANT ALL ON TABLE "public"."user_profiles" TO "anon";
GRANT ALL ON TABLE "public"."user_profiles" TO "authenticated";
GRANT ALL ON TABLE "public"."user_profiles" TO "service_role";









ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "service_role";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "service_role";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "service_role";































