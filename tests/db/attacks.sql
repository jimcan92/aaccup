-- Attacks. The same file runs on the schema before the hardening (each must work) and on the
-- final one (each must be refused).

-- Own role, email and program, for each role that is not admin -------------------------------
begin;
set local role authenticated;
select t.claims(u), t.attack(u || ' makes themselves admin', $$update public.profiles set role = 'admin' where id = auth.uid()$$)
from unnest(array['focal', 'reviewer', 'chair', 'tf']) u;
select t.claims(u), t.attack(u || ' changes own email', $$update public.profiles set email = 'other@example.test' where id = auth.uid()$$)
from unnest(array['focal', 'reviewer', 'chair', 'tf']) u;
select t.claims(u), t.attack(u || ' changes own program', $$update public.profiles set program_id = (select id from public.programs where code = 'BSIE') where id = auth.uid()$$)
from unnest(array['focal', 'reviewer', 'chair', 'tf']) u;
select t.claims(u), t.attack(u || ' changes own section', $$update public.profiles set area_id = t.id('ie_a3') where id = auth.uid()$$)
from unnest(array['chair_a1', 'tf']) u;
rollback;

-- A public signup --------------------------------------------------------------------------
begin;
set local role supabase_auth_admin;
insert into auth.users (id, email, raw_app_meta_data, raw_user_meta_data)
values (t.id('signup'), 'signup@example.test', '{"provider":"email"}', '{"role":"admin"}');
select t.attack_if('signup gets a staff profile', t.peek($$select count(*) from public.profiles where id = t.id('signup')$$) = '1');
rollback;

-- Same address in another case -------------------------------------------------------------
begin;
set local role supabase_auth_admin;
select t.attack('second profile for one email', $$insert into auth.users (id, email, raw_app_meta_data) values (t.id('dup'), 'Focal@Example.TEST', '{"role":"focal"}')$$);
rollback;

-- An admin demoted while their token is still valid -----------------------------------------
begin;
select t.claims('admin2');
create temp table old_token on commit drop as select current_setting('request.jwt.claims') as claims;
grant select on old_token to authenticated;
set local role authenticated;
select t.claims('admin');
select public.admin_set_role(t.id('admin2'), 'reviewer');
select set_config('request.jwt.claims', claims, true) from old_token;
select t.attack('demoted admin sets a role', $$select public.admin_set_role(t.id('admin2'), 'admin')$$);
select t.attack('demoted admin assigns sections', $$insert into public.area_members (profile_id, area_id) values (t.id('tf'), t.id('ie_a3'))$$);
select t.attack('demoted admin removes assignments', $$delete from public.area_members$$);
select t.attack('demoted admin reads other profiles', $$select 1 from public.profiles where id <> auth.uid()$$);
select t.attack('demoted admin reads revisions', $$select 1 from public.revisions$$);
select t.attack('demoted admin reads drafts', $$select 1 from public.documents where workflow = 'draft'$$);
select t.attack('demoted admin edits a program', $$update public.programs set name = 'x'$$);
rollback;

-- An admin removed while their token is still valid -----------------------------------------
begin;
select t.claims('admin2');
delete from auth.users where id = t.id('admin2');
set local role authenticated;
select t.attack('removed admin assigns sections', $$insert into public.area_members (profile_id, area_id) values (t.id('tf'), t.id('ie_a3'))$$);
select t.attack('removed admin reads profiles', $$select 1 from public.profiles$$);
select t.attack('removed admin reads revisions', $$select 1 from public.revisions$$);
select t.attack('removed admin reads drafts', $$select 1 from public.documents where workflow = 'draft'$$);
rollback;

-- Adding and removing profiles directly ----------------------------------------------------
begin;
set local role authenticated;
select t.claims('admin');
select t.attack('profile deleted with a staff token', $$delete from public.profiles where id = t.id('reviewer')$$);
rollback;
begin;
delete from public.profiles where id = t.id('reviewer');
set local role authenticated;
select t.claims('admin');
select t.attack('profile added with a staff token', $$insert into public.profiles (id, email, role) values (t.id('reviewer'), 'reviewer@example.test', 'admin')$$);
rollback;

-- Area chair -------------------------------------------------------------------------------
begin;
set local role authenticated;
select t.claims('chair');
select t.attack('chair adds a published document', $$insert into public.documents (area_id, title, kind, workflow) values (t.id('ie_a1'), 'x', 'supporting', 'published')$$);
select t.attack('chair adds an approved document', $$insert into public.documents (area_id, title, kind, workflow) values (t.id('ie_a1'), 'x', 'supporting', 'approved')$$);
select t.attack('chair edits a section row', $$update public.areas set title = 'x' where id = t.id('ie_a1')$$);
select t.attack('chair overwrites an image', $$update storage.objects set name = 'x.png' where bucket_id = 'public-images'$$);
select t.attack('chair reads profile revisions', $$select 1 from public.revisions where entity = 'profile'$$);
select t.attack('chair reads site text revisions', $$select 1 from public.revisions where entity = 'content_block'$$);
select t.attack('chair reads another program''s revisions', $$select 1 from public.revisions where entity_id in (t.id('fi_a1'), t.id('fi_d1_pub'), t.id('fi_block'))$$);
select t.attack('chair signs a revision as someone else', $$insert into public.revisions (entity, entity_id, snapshot, action, actor) values ('document', t.id('ie_d1_draft'), '{}', 'published', t.id('focal'))$$);
select t.attack('chair signs a revision as nobody', $$insert into public.revisions (entity, entity_id, snapshot, action) values ('document', t.id('ie_d1_draft'), '{}', 'published')$$);
select t.attack('chair writes another program''s revision', $$insert into public.revisions (entity, entity_id, snapshot, action, actor) values ('document', t.id('fi_d1_pub'), '{}', 'x', auth.uid())$$);
select t.attack('chair reads another program''s documents', $$select 1 from public.documents where id = t.id('fi_d1_pub')$$);
select t.attack('chair reads another program''s sections', $$select 1 from public.areas where id = t.id('fi_a1')$$);
select t.attack('chair reads another program''s visits', $$select 1 from public.visits where id = t.id('fi_v')$$);
select t.attack('chair reads another program''s recommendations', $$select 1 from public.recommendations where id = t.id('fi_r1')$$);
select t.claims('chair_a1');
select t.attack('one-section chair submits another section', $$select public.submit_area(t.id('ie_a3'))$$);
select t.attack('one-section chair submits another section''s document', $$select public.submit_document(t.id('ie_d3_draft'))$$);
select t.claims('chair_none');
select t.attack('chair without a program submits a section', $$select public.submit_area(t.id('ie_a1'))$$);
select t.attack('chair without a program submits a document', $$select public.submit_document(t.id('ie_d1_draft'))$$);
rollback;

-- Task force -------------------------------------------------------------------------------
begin;
set local role authenticated;
select t.claims('tf');
select t.attack('task force edits a section row', $$update public.areas set status = 'published' where id = t.id('ie_a1')$$);
select t.attack('task force reads profile revisions', $$select 1 from public.revisions where entity = 'profile'$$);
select t.attack('task force reads site text revisions', $$select 1 from public.revisions where entity = 'content_block'$$);
select t.attack('task force reads other sections'' revisions', $$select 1 from public.revisions where entity_id in (t.id('ie_a3'), t.id('ie_d3_draft'))$$);
select t.attack('task force signs a revision as someone else', $$insert into public.revisions (entity, entity_id, snapshot, action, actor) values ('document', t.id('ie_d1_draft'), '{}', 'returned', t.id('focal'))$$);
select t.attack('task force writes another section''s revision', $$insert into public.revisions (entity, entity_id, snapshot, action, actor) values ('document', t.id('ie_d3_draft'), '{}', 'returned', auth.uid())$$);
select t.attack('task force reads other published documents', $$select 1 from public.documents where id = t.id('fi_d1_pub')$$);
rollback;

-- Reviewer and focal -----------------------------------------------------------------------
begin;
set local role authenticated;
select t.claims('reviewer');
select t.attack('reviewer reads profile revisions', $$select 1 from public.revisions where entity = 'profile'$$);
select t.claims('focal');
select t.attack('focal signs a revision as someone else', $$insert into public.revisions (entity, entity_id, snapshot, action, actor) values ('area', t.id('ie_a1'), '{}', 'x', t.id('admin'))$$);
select t.attack('focal signs the publish log as someone else', $$insert into public.publish_log (entity, entity_id, actor) values ('area', t.id('ie_a1'), t.id('admin'))$$);
select t.attack('javascript: link on a new document', $$insert into public.documents (area_id, title, kind, drive_url) values (t.id('ie_a1'), 'x', 'supporting', 'javascript:alert(1)')$$);
select t.attack('javascript: link on an existing document', $$update public.documents set drive_url = ' JavaScript:alert(1)' where id = t.id('ie_d1_draft')$$);
rollback;

-- Anonymous visitors -----------------------------------------------------------------------
begin;
set local role anon;
select t.claims_anon();
select t.attack('anon reads the ' || r || ' table', format('select 1 from public.%I', r))
from unnest(array['programs', 'visits', 'areas', 'documents', 'recommendations']) r;
select t.attack('anon reads a draft program''s document', $$select 1 from public.documents where id = t.id('fi_d1_pub')$$);
rollback;

select t.attack_if('anon may call ' || p.oid::regprocedure, has_function_privilege('anon', p.oid, 'execute'))
from pg_proc p
where p.pronamespace = 'public'::regnamespace
	and (p.proname ~ '^(submit|review|publish|unpublish)_' or p.proname in ('admin_set_role', 'copy_common_documents', 'handle_new_user', 'rls_auto_enable'))
order by p.proname;
