-- CTU Moalboal AACCUP — security hardening
--
-- Fixes from the security review (finding IDs in each block). Safe to rerun.
--   F1  staff could change their own role by updating their profiles row
--   F2  every new auth user got a staff profile
--   F3  a direct insert could create an already-published document
--   F4  document links must be web links

begin;

-- ---------------------------------------------------------------------------
-- F1: profiles — staff may change their own name only
-- ---------------------------------------------------------------------------

-- The "profiles update self name" policy allows the whole row, so limit the columns instead.
-- Role, program and section are changed by admin_set_role() (security definer, not affected
-- by this revoke); the People page only ever updates full_name directly.
revoke update on public.profiles from anon, authenticated;
grant update (full_name) on public.profiles to authenticated;

-- Second lock: role and email never change from a staff or anonymous session, whatever the
-- grants are. The service role passes, like in the other guards; so does anything that does
-- not run as anon/authenticated: admin_set_role() (runs as its owner, after its own admin
-- check) and the SQL editor.
create or replace function public.guard_profile_identity()
returns trigger
language plpgsql
as $$
begin
	if new.role is not distinct from old.role and new.email is not distinct from old.email then
		return new;
	end if;

	if coalesce(auth.jwt() ->> 'role', '') = 'service_role'
		or current_user not in ('anon', 'authenticated') then
		return new;
	end if;

	raise exception 'Only an admin can change a role or email, on the People page';
end;
$$;

drop trigger if exists profiles_identity_guard on public.profiles;
create trigger profiles_identity_guard before update on public.profiles
for each row execute function public.guard_profile_identity();

-- ---------------------------------------------------------------------------
-- F2: new auth user -> profile, only for people the server added
-- ---------------------------------------------------------------------------

-- The People page creates the auth user with a staff role in app_metadata, which only the
-- service role can write. Any other new user (a public signup, if signups are ever on) gets
-- no profile, so no staff access.
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
	if new.email is null
		or coalesce(new.raw_app_meta_data ->> 'role', '') not in (
			select unnest(enum_range(null::public.user_role))::text
		) then
		return new;
	end if;

	insert into public.profiles (id, email, full_name, role)
	values (
		new.id,
		new.email,
		coalesce(new.raw_user_meta_data ->> 'full_name', ''),
		'area_chair'
	)
	on conflict (id) do nothing;

	return new;
end;
$$;

-- Also on a change of app_metadata: Supabase Auth may store the app_metadata passed to
-- createUser right after the insert, in the same transaction. Existing profiles are untouched.
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
after insert or update of raw_app_meta_data on auth.users
for each row execute function public.handle_new_user();

-- ---------------------------------------------------------------------------
-- F3: documents — the workflow guard also covers inserts
-- ---------------------------------------------------------------------------

-- Like guard_program_block(): an area chair adds drafts only. Admins, focal persons and task
-- force members (in their own sections, by RLS) may add published links, as before.
create or replace function public.guard_document_workflow()
returns trigger
language plpgsql
as $$
begin
	if coalesce(auth.jwt() ->> 'role', '') = 'service_role' then
		return new;
	end if;

	if tg_op = 'INSERT' then
		if public.jwt_role() = 'area_chair' and new.workflow <> 'draft' then
			raise exception 'Area chairs add documents as drafts';
		end if;
		return new;
	end if;

	if public.jwt_role() = 'area_chair'
		and new.workflow in ('approved', 'published') then
		raise exception 'Area chairs can submit for review, not approve or publish';
	end if;

	return new;
end;
$$;

drop trigger if exists documents_workflow_guard on public.documents;
create trigger documents_workflow_guard before insert or update on public.documents
for each row execute function public.guard_document_workflow();

-- ---------------------------------------------------------------------------
-- F4: documents.drive_url is a web link
-- ---------------------------------------------------------------------------

-- Blocks javascript:, data: and similar links. http:// stays allowed because the document
-- forms accept it (isHttpUrl, bulk paste). NOT VALID: existing rows are not checked now, but
-- a row is checked the next time it is inserted or updated.
alter table public.documents drop constraint if exists documents_drive_url_web;
alter table public.documents
	add constraint documents_drive_url_web
	check (drive_url is null or drive_url = '' or drive_url ~* '^https?://') not valid;

commit;
