-- A Postgres that looks like Supabase from the inside: the three API roles, auth.uid(),
-- request.jwt.claims, and the auth tables Absorb reads (users, sessions, refresh_tokens).
do $$ declare r text; begin
  foreach r in array array['anon', 'authenticated', 'service_role'] loop
    if not exists (select 1 from pg_roles where rolname = r) then execute format('create role %I nologin', r); end if;
  end loop;
end $$;
create schema if not exists auth;
create table if not exists auth.users (id uuid primary key, email text);
create table if not exists auth.sessions (
  id uuid primary key, user_id uuid references auth.users(id), created_at timestamptz default now(),
  updated_at timestamptz default now(), refreshed_at timestamp, user_agent text, ip inet);
create table if not exists auth.audit_log_entries (id uuid primary key default gen_random_uuid(), payload json, created_at timestamptz default now(), ip_address varchar(64) default '');
create table if not exists auth.refresh_tokens (id bigserial primary key, session_id uuid, token text);
create or replace function auth.uid() returns uuid language sql stable as $$
  select nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub', '')::uuid
$$;
alter role service_role bypassrls;  -- as in Supabase
grant usage on schema auth to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;
