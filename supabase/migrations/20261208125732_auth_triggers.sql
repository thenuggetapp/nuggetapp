-- Triggers on Supabase-managed tables (auth/storage) that call our own functions.
-- supabase db dump skips these schemas, so they are copied here from PROD (read-only).
CREATE OR REPLACE TRIGGER "on_auth_user_created" AFTER INSERT ON "auth"."users" FOR EACH ROW EXECUTE FUNCTION "public"."handle_new_user"();
