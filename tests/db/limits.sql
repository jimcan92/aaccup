-- Limits on the final schema that are not in attacks.sql: they already held before the
-- hardening, or need the exact kind of refusal.

begin;
set local role authenticated;
select t.claims('chair');
select t.denied('chair cannot call admin_set_role', $$select public.admin_set_role(auth.uid(), 'admin')$$, 'P0001');
select t.denied('chair cannot change own role (grant)', $$update public.profiles set role = 'admin' where id = auth.uid()$$, '42501');
select t.denied('chair cannot rename someone else', $$update public.profiles set full_name = 'x' where id = t.id('focal')$$);
select t.denied('chair cannot publish by update', $$update public.documents set workflow = 'published' where id = t.id('ie_d1_draft')$$, 'P0001');
select t.denied('chair cannot call publish_document', $$select public.publish_document(t.id('ie_d1_draft'))$$, 'P0001');
select t.denied('chair cannot call publish_area', $$select public.publish_area(t.id('ie_a1'))$$, 'P0001');
select t.denied('chair cannot submit another program''s section', $$select public.submit_area(t.id('fi_a2'))$$, 'P0001');
select t.denied('chair cannot submit another program''s document', $$select public.submit_document(t.id('fi_d2_draft'))$$, 'P0001');
select t.denied('chair cannot add to another program', $$insert into public.documents (area_id, title, kind) values (t.id('fi_a1'), 'x', 'supporting')$$, '42501');
select t.denied('chair cannot delete a document', $$delete from public.documents where id = t.id('ie_d1_draft')$$);
select t.denied('chair cannot read other profiles', $$select 1 from public.profiles where id <> auth.uid()$$);
select t.denied('chair cannot write a profile revision', $$insert into public.revisions (entity, entity_id, snapshot, action, actor) values ('profile', auth.uid(), '{}', 'x', auth.uid())$$, '42501');
select t.denied('chair cannot write the publish log', $$insert into public.publish_log (entity, actor) values ('area', auth.uid())$$, '42501');
select t.claims('chair_a1');
select t.denied('one-section chair cannot add to another section', $$insert into public.documents (area_id, title, kind) values (t.id('ie_a3'), 'x', 'supporting')$$, '42501');
select t.denied('one-section chair cannot edit another section''s document', $$update public.documents set title = 'x' where id = t.id('ie_d3_draft')$$);
select t.claims('tf');
select t.denied('task force cannot publish another section''s document', $$select public.publish_document(t.id('ie_d3_draft'))$$, 'P0001');
select t.denied('task force cannot publish another section', $$select public.publish_area(t.id('ie_a3'))$$, 'P0001');
select t.denied('task force cannot submit another section', $$select public.submit_area(t.id('ie_a3'))$$, 'P0001');
select t.denied('task force cannot add to another section', $$insert into public.documents (area_id, title, kind) values (t.id('ie_a3'), 'x', 'supporting')$$, '42501');
select t.denied('task force cannot assign themselves', $$insert into public.area_members (profile_id, area_id) values (auth.uid(), t.id('ie_a3'))$$, '42501');
select t.allowed('task force sees only own sections', $$select 1 from public.areas$$, 2);
select t.allowed('task force sees only own documents', $$select 1 from public.documents$$, 4);
select t.allowed('task force sees only own revisions', $$select 1 from public.revisions$$, 2);
select t.claims('chair');
select t.allowed('chair sees only own program''s sections', $$select 1 from public.areas$$, 5);
select t.allowed('chair sees published programs', $$select 1 from public.programs$$, 1);
rollback;

-- A removed admin. Not in attacks.sql: on the old schema a foreign key happened to stop this one.
begin;
select t.claims('admin2');
delete from auth.users where id = t.id('admin2');
set local role authenticated;
select t.same('removed admin has no role', public.jwt_role(), 'anon');
select t.denied('removed admin cannot set a role', $$select public.admin_set_role(t.id('chair'), 'admin')$$, 'P0001');
rollback;

-- An area chair moved to another program: the old token follows the profile.
begin;
select t.claims('chair_a1');
update public.profiles set program_id = (select id from public.programs where code = 'BSFI'), area_id = null where id = t.id('chair_a1');
set local role authenticated;
select t.denied('moved chair cannot read the old program''s documents', $$select 1 from public.documents where area_id = t.id('ie_a1')$$);
select t.allowed('moved chair reads the new program''s documents', $$select 1 from public.documents$$, 2);
rollback;

-- Staff made in Supabase with a role that does not exist.
begin;
set local role supabase_auth_admin;
insert into auth.users (id, email, raw_app_meta_data) values (t.id('odd'), 'odd@example.test', '{"role":"superuser"}');
select t.same('unknown role gets no profile', t.peek($$select count(*) from public.profiles where id = t.id('odd')$$), '0');
rollback;

-- Links.
begin;
set local role authenticated;
select t.claims('focal');
select t.denied('javascript: link refused by the constraint', $$insert into public.documents (area_id, title, kind, drive_url) values (t.id('ie_a1'), 'x', 'supporting', 'javascript:alert(1)')$$, '23514');
select t.denied('data: link refused', $$insert into public.documents (area_id, title, kind, drive_url) values (t.id('ie_a1'), 'x', 'supporting', 'data:text/html,x')$$, '23514');
rollback;

-- Every function has a fixed search_path; nobody signed in may call trigger functions.
select t.same('functions without a fixed search_path',
	(select string_agg(p.proname, ', ') from pg_proc p where p.pronamespace = 'public'::regnamespace
		and not exists (select 1 from unnest(p.proconfig) c where c like 'search_path=%')), null);
select t.ok('authenticated cannot call ' || f, not has_function_privilege('authenticated', f, 'execute'))
from unnest(array['public.handle_new_user()', 'public.rls_auto_enable()']) f;
select t.ok('authenticated keeps ' || p.proname, has_function_privilege('authenticated', p.oid, 'execute'))
from pg_proc p
where p.pronamespace = 'public'::regnamespace
	and (p.proname ~ '^(submit|review|publish|unpublish)_' or p.proname in ('admin_set_role', 'copy_common_documents'));

-- Draft programs stay hidden from staff who do not work in them; home page blocks are not a chair's.
begin;
set local role authenticated;
select t.claims(u), t.denied(u || ' cannot read another draft program', $$select 1 from public.programs where code = 'BSFI'$$)
from unnest(array['chair', 'chair_a1', 'chair_none', 'tf']) u;
select t.claims('chair_none');
select t.denied('chair without a program cannot submit a home page block', $$select public.submit_program_block(t.id('home_block'))$$, 'P0001');
rollback;
