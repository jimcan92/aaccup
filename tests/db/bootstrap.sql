-- What the migrations need from Supabase, on a plain throwaway Postgres. Runs as the superuser
-- (supabase_admin); the migrations then run as "postgres", which is not a superuser, as on Supabase.

create role postgres login nosuperuser createdb createrole bypassrls;
create role anon nologin noinherit;
create role authenticated nologin noinherit;
create role service_role nologin noinherit bypassrls;
create role supabase_auth_admin nologin noinherit;
create role supabase_storage_admin nologin noinherit;
-- Supabase lets "postgres" manage triggers on auth.users and policies on storage.objects through
-- an extension (supautils); membership stands in for that here.
grant supabase_auth_admin, supabase_storage_admin to postgres;

create database app owner postgres;
\connect app

create schema extensions;
create extension pgcrypto schema extensions;
grant usage on schema extensions, public to anon, authenticated, service_role;

-- Everything "postgres" creates in public is granted to all three API roles by name.
alter default privileges for role postgres in schema public
	grant all on tables to anon, authenticated, service_role;
alter default privileges for role postgres in schema public
	grant all on functions to anon, authenticated, service_role;
alter default privileges for role postgres in schema public
	grant all on sequences to anon, authenticated, service_role;

-- auth
create schema auth authorization supabase_auth_admin;
grant usage on schema auth to anon, authenticated, service_role, postgres;

create table auth.users (
	id uuid primary key,
	email text,
	raw_app_meta_data jsonb,
	raw_user_meta_data jsonb,
	created_at timestamptz default now()
);
create unique index users_email_key on auth.users (email);
alter table auth.users owner to supabase_auth_admin;
alter table auth.users enable row level security;

create function auth.jwt() returns jsonb language sql stable as $$
	select coalesce(
		nullif(current_setting('request.jwt.claim', true), ''),
		nullif(current_setting('request.jwt.claims', true), '')
	)::jsonb
$$;
create function auth.uid() returns uuid language sql stable as $$
	select (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')::uuid
$$;
create function auth.role() returns text language sql stable as $$
	select nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role'
$$;

-- storage
create schema storage authorization supabase_storage_admin;
grant usage on schema storage to anon, authenticated, service_role, postgres;

create table storage.buckets (
	id text primary key,
	name text not null,
	public boolean default false,
	file_size_limit bigint,
	allowed_mime_types text[]
);
create table storage.objects (
	id uuid primary key default gen_random_uuid(),
	bucket_id text references storage.buckets(id),
	name text,
	metadata jsonb
);
alter table storage.buckets owner to supabase_storage_admin;
alter table storage.objects owner to supabase_storage_admin;
alter table storage.buckets enable row level security;
alter table storage.objects enable row level security;
grant all on storage.buckets, storage.objects to anon, authenticated, service_role, postgres;

-- Supabase adds this function to some projects; the migration handles it when it is there.
set role postgres;
create function public.rls_auto_enable() returns event_trigger language plpgsql
security definer set search_path = pg_catalog as $$ begin end $$;
reset role;
