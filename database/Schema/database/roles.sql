-- Custom database roles. Passwords/password hashes are intentionally excluded.
-- Re-set LOGIN role passwords securely on the destination project.

CREATE ROLE "supabase_privileged_role" WITH NOSUPERUSER INHERIT NOCREATEROLE NOCREATEDB NOLOGIN NOREPLICATION NOBYPASSRLS CONNECTION LIMIT -1;
CREATE ROLE "supabase_realtime_admin" WITH NOSUPERUSER NOINHERIT NOCREATEROLE NOCREATEDB NOLOGIN NOREPLICATION NOBYPASSRLS CONNECTION LIMIT -1;

GRANT "anon" TO "supabase_realtime_admin";
GRANT "authenticated" TO "supabase_realtime_admin";
GRANT "service_role" TO "supabase_realtime_admin";
GRANT "supabase_privileged_role" TO "postgres";
GRANT "supabase_privileged_role" TO "supabase_etl_admin";