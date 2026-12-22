-- CTU Moalboal AACCUP — security hardening, part 2
-- Run after 202612130001_security_hardening.sql. Works with the app version deployed before it
-- and the one after it. Safe to rerun.
--
--   1  one profile per email address, whatever the case
--   2  a demoted or removed person's old token stops working at once
--   3  profiles are added and removed by the server only
--   4  revisions and publish log: people see and write only what is theirs to see and write
--   5  area chairs and task force members no longer update section rows directly
--   6  only admins and focal persons replace uploaded images
--   7  area chairs submit in their own program, and their own section when they have one
--   8  published_folder_document(): the public folder browser's lookup
--   9  anonymous visitors cannot call the staff functions
--  10  every function has a fixed search_path
--  11  staff can open the program they work in while it is still a draft
--
-- Before running, both of these should return no rows:
--   select lower(email) from public.profiles group by 1 having count(*) > 1;
--   select p.email from public.profiles p join auth.users u on u.id = p.id
--     where p.role::text is distinct from u.raw_app_meta_data ->> 'role';
-- The first would stop this script. Anyone in the second loses staff access until an admin
-- saves their role again on the People page.

begin;

-- ---------------------------------------------------------------------------
-- 1: one profile per email
-- ---------------------------------------------------------------------------

create unique index if not exists profiles_email_lower_key on public.profiles (lower(email));

-- ---------------------------------------------------------------------------
-- 2: role, program and section come from the live profile
-- ---------------------------------------------------------------------------

-- A token keeps its claims until it expires, so the claim alone is not enough: it must still
-- match the profile. No profile, or a different role now: 'anon'. The app refreshes the token
-- when the role changes, so staff only notice a promotion or demotion taking effect.
-- security definer: reads profiles without going through its RLS (whose policies call jwt_role()).
create or replace function public.jwt_role()
returns text
language sql
stable
security definer
set search_path = public
as $$
	select coalesce(
		(
			select p.role::text
			from public.profiles p
			where p.id = auth.uid()
				and p.role::text = (auth.jwt() -> 'app_metadata' ->> 'role')
		),
		'anon'
	);
$$;

create or replace function public.jwt_program_id()
returns uuid
language sql
stable
security definer
set search_path = public
as $$
	select p.program_id from public.profiles p where p.id = auth.uid();
$$;

create or replace function public.jwt_area_id()
returns uuid
language sql
stable
security definer
set search_path = public
as $$
	select p.area_id from public.profiles p where p.id = auth.uid();
$$;

-- The policies call these for every kind of visitor. They only ever describe the caller.
grant execute on function public.jwt_role() to anon, authenticated, service_role;
grant execute on function public.jwt_program_id() to anon, authenticated, service_role;
grant execute on function public.jwt_area_id() to anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 3: profiles are added and removed by the server only
-- ---------------------------------------------------------------------------

-- The People page adds and removes people with the service role, and admin_set_role() changes
-- roles. Changing a name (update of full_name, see part 1) still works.
revoke insert, delete on public.profiles from anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4: revisions and publish log
-- ---------------------------------------------------------------------------

-- True when the revision is about something in the caller's program (area chair, the same reach
-- as "area chair read documents") or sections (task force). Other roles: false.
-- security definer: looks up the area without depending on what the caller may read.
create or replace function public.is_own_revision(p_entity text, p_entity_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
	select case public.jwt_role()
		when 'area_chair' then
			case p_entity
				when 'area' then exists (
					select 1 from public.areas a
					where a.id = p_entity_id and a.program_id = public.jwt_program_id()
				)
				when 'document' then exists (
					select 1 from public.documents d join public.areas a on a.id = d.area_id
					where d.id = p_entity_id and a.program_id = public.jwt_program_id()
				)
				when 'program_block' then exists (
					select 1 from public.program_blocks b
					where b.id = p_entity_id and b.program_id = public.jwt_program_id()
				)
				else false
			end
		when 'task_force' then
			case p_entity
				when 'area' then public.is_area_member(p_entity_id)
				when 'document' then exists (
					select 1 from public.documents d
					where d.id = p_entity_id and public.is_area_member(d.area_id)
				)
				else false
			end
		else false
	end;
$$;

revoke all on function public.is_own_revision(text, uuid) from public, anon;
grant execute on function public.is_own_revision(text, uuid) to authenticated, service_role;

-- Snapshots of profiles hold emails and roles: admins and focal persons only.
drop policy if exists "staff read revisions" on public.revisions;
create policy "staff read revisions" on public.revisions
for select to authenticated using (
	public.jwt_role() in ('admin', 'focal')
	or (public.jwt_role() = 'reviewer' and entity <> 'profile')
	or public.is_own_revision(entity, entity_id)
);

-- Everyone signs with their own name.
drop policy if exists "staff write revisions" on public.revisions;
create policy "staff write revisions" on public.revisions
for insert to authenticated with check (
	actor = auth.uid()
	and (
		public.jwt_role() in ('admin', 'focal')
		or public.is_own_revision(entity, entity_id)
	)
);

drop policy if exists "staff write publish log" on public.publish_log;
create policy "staff write publish log" on public.publish_log
for insert to authenticated with check (
	actor = auth.uid()
	and public.jwt_role() in ('admin', 'focal')
);

-- ---------------------------------------------------------------------------
-- 5: section rows
-- ---------------------------------------------------------------------------

-- The app edits section details as admin or focal, submits and publishes through the functions
-- below, and syncs Drive with the service role. These two policies only allowed going around it.
drop policy if exists "area chair update areas" on public.areas;
drop policy if exists "task force update areas" on public.areas;

-- ---------------------------------------------------------------------------
-- 6: uploaded images
-- ---------------------------------------------------------------------------

-- Area chairs still upload new images; the app never overwrites one.
drop policy if exists "editors update public images" on storage.objects;
create policy "editors update public images" on storage.objects
for update to authenticated using (
	bucket_id = 'public-images'
	and public.jwt_role() in ('admin', 'focal')
);

-- ---------------------------------------------------------------------------
-- 7: area chairs submit in their own program and section
-- ---------------------------------------------------------------------------

-- "<>" let a chair without a program through (null), and the section limit was not checked.
create or replace function public.submit_area(p_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
	v_role text := public.jwt_role();
	v_area public.areas;
begin
	if v_role not in ('admin', 'focal', 'area_chair', 'task_force') then
		raise exception 'Not allowed';
	end if;

	select * into v_area from public.areas where id = p_id;

	if v_area.id is null then
		raise exception 'Area not found';
	end if;

	if v_role = 'area_chair' and v_area.program_id is distinct from public.jwt_program_id() then
		raise exception 'Area is outside your program';
	end if;

	if v_role = 'area_chair' and public.jwt_area_id() is not null and v_area.id <> public.jwt_area_id() then
		raise exception 'Area is not assigned to you';
	end if;

	if v_role = 'task_force' and not public.is_area_member(p_id) then
		raise exception 'Area is not assigned to you';
	end if;

	update public.areas
	set status = 'in_review', updated_by = auth.uid()
	where id = p_id and status in ('draft', 'approved');

	if not found then
		raise exception 'Area not found or not submittable';
	end if;

	insert into public.revisions (entity, entity_id, snapshot, action, actor)
	values ('area', p_id, to_jsonb(v_area), 'submitted', auth.uid());
end;
$$;

create or replace function public.submit_document(p_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
	v_role text := public.jwt_role();
	v_doc public.documents;
	v_program uuid;
begin
	if v_role not in ('admin', 'focal', 'area_chair', 'task_force') then
		raise exception 'Not allowed';
	end if;

	select d.* into v_doc
	from public.documents d
	where d.id = p_id;

	if v_doc.id is null then
		raise exception 'Document not found';
	end if;

	select a.program_id into v_program
	from public.areas a
	where a.id = v_doc.area_id;

	if v_role = 'area_chair' and v_program is distinct from public.jwt_program_id() then
		raise exception 'Document is outside your program';
	end if;

	if v_role = 'area_chair' and public.jwt_area_id() is not null and v_doc.area_id <> public.jwt_area_id() then
		raise exception 'Document is outside your section';
	end if;

	if v_role = 'task_force' and not public.is_area_member(v_doc.area_id) then
		raise exception 'Document is outside your sections';
	end if;

	update public.documents
	set workflow = 'in_review', updated_by = auth.uid()
	where id = p_id and workflow in ('draft', 'approved');

	if not found then
		raise exception 'Document not found or not submittable';
	end if;

	insert into public.revisions (entity, entity_id, snapshot, action, actor)
	values ('document', p_id, to_jsonb(v_doc), 'submitted', auth.uid());
end;
$$;

-- Home page blocks have no program, and neither may a chair: that is not a match.
create or replace function public.submit_program_block(p_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
	v_role text := public.jwt_role();
	v_block public.program_blocks;
begin
	if v_role not in ('admin', 'focal', 'area_chair') then
		raise exception 'Not allowed';
	end if;

	select * into v_block from public.program_blocks where id = p_id;
	if v_block.id is null then
		raise exception 'Block not found';
	end if;
	if v_role = 'area_chair'
		and (v_block.program_id is null or v_block.program_id is distinct from public.jwt_program_id()) then
		raise exception 'Block is outside your program';
	end if;

	update public.program_blocks set status = 'in_review', updated_by = auth.uid() where id = p_id;

	insert into public.revisions (entity, entity_id, snapshot, action, actor)
	values ('program_block', p_id, to_jsonb(v_block), 'submitted', auth.uid());
end;
$$;

-- ---------------------------------------------------------------------------
-- 8: public folder browser
-- ---------------------------------------------------------------------------

-- One folder document, only when everything above it is published too. Replaces the direct
-- table read in /api/drive-folder.
create or replace function public.published_folder_document(p_id uuid)
returns table (drive_url text, shown_files text[])
language sql
stable
security definer
set search_path = public
as $$
	select d.drive_url, d.shown_files
	from public.documents d
	join public.areas a on a.id = d.area_id
	join public.visits v on v.id = a.visit_id
	join public.programs p on p.id = v.program_id
	where d.id = p_id
		and d.workflow = 'published'
		and a.status = 'published'
		and v.workflow = 'published'
		and p.status = 'published';
$$;

revoke all on function public.published_folder_document(uuid) from public;
grant execute on function public.published_folder_document(uuid) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 9: staff functions are for signed-in people
-- ---------------------------------------------------------------------------

-- Supabase grants every new function to anon by name, so the earlier "revoke ... from public"
-- left anon in. Each function also checks the role itself; this closes the door before that.
-- Left open on purpose: published_*(), and jwt_*() and is_area_member(), which policies call.
revoke execute on function public.admin_set_role(uuid, public.user_role, uuid, uuid) from public, anon;
revoke execute on function public.submit_content_block(uuid) from public, anon;
revoke execute on function public.review_content_block(uuid, boolean) from public, anon;
revoke execute on function public.publish_content_block(uuid) from public, anon;
revoke execute on function public.submit_area(uuid) from public, anon;
revoke execute on function public.publish_area(uuid) from public, anon;
revoke execute on function public.submit_document(uuid) from public, anon;
revoke execute on function public.publish_document(uuid) from public, anon;
revoke execute on function public.submit_program_block(uuid) from public, anon;
revoke execute on function public.publish_program_block(uuid) from public, anon;
revoke execute on function public.unpublish_program_block(uuid) from public, anon;
revoke execute on function public.copy_common_documents(uuid, uuid) from public, anon;

-- Trigger functions: nobody calls them directly (triggers still run).
revoke execute on function public.handle_new_user() from public, anon, authenticated;

-- Supabase adds this one to some projects.
do $$
begin
	if to_regprocedure('public.rls_auto_enable()') is not null then
		revoke execute on function public.rls_auto_enable() from public, anon, authenticated;
	end if;
end $$;

-- ---------------------------------------------------------------------------
-- 10: fixed search_path on the remaining functions
-- ---------------------------------------------------------------------------

alter function public.touch_updated_at() set search_path = public;
alter function public.set_updated_by() set search_path = public;
alter function public.guard_area_workflow() set search_path = public;
alter function public.guard_document_workflow() set search_path = public;
alter function public.guard_program_block() set search_path = public;
alter function public.areas_sync_program() set search_path = public;
alter function public.guard_profile_identity() set search_path = public;

-- ---------------------------------------------------------------------------
-- 11: staff read the program they work in, whatever its status
-- ---------------------------------------------------------------------------

-- Only published programs were readable below focal, so hiding a program also hid it from its own
-- area chairs and task force: their sections and documents loaded without a program.
drop policy if exists "staff read own programs" on public.programs;
create policy "staff read own programs" on public.programs
for select to authenticated using (
	public.jwt_role() = 'reviewer'
	or (public.jwt_role() = 'area_chair' and id = public.jwt_program_id())
	or (
		public.jwt_role() = 'task_force'
		and exists (select 1 from public.areas a where a.program_id = programs.id and public.is_area_member(a.id))
	)
);

commit;
