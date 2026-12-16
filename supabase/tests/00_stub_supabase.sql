-- Local test stand-in for the parts of Supabase the migrations rely on.
-- NOT applied to the real project. Tests "sign in" by: set local role authenticated; set local test.uid = '<uuid>';
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
end $$;
create schema auth;
create table auth.users (id uuid primary key, email text);
create function auth.uid() returns uuid language sql stable as
  $$ select nullif(current_setting('test.uid', true), '')::uuid $$;
grant usage on schema auth to authenticated, anon;
grant execute on function auth.uid() to authenticated, anon;
create schema extensions;
grant usage on schema extensions to authenticated, anon;
grant usage on schema public to authenticated, anon;
-- Like Supabase: new tables in public start out readable and writable by anon and authenticated (RLS still applies).
alter default privileges in schema public grant all on tables to anon, authenticated;
-- Supabase's live-updates channel list.
create publication supabase_realtime;
-- Supabase Vault stand-in: secrets the owner types into the dashboard.
create schema vault;
create table vault.secrets (id uuid primary key default gen_random_uuid(), name text unique, secret text);
create view vault.decrypted_secrets as select id, name, secret as decrypted_secret from vault.secrets;
