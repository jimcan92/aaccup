-- What each role does in the app, with its own token. Runs after part 2 (while the older app is
-- still deployed) and on the final schema.

-- Admin -------------------------------------------------------------------------------------
begin;
set local role authenticated;
select t.claims('admin');
select t.does('admin edits a section', $$update public.areas set title = 'New title' where id = t.id('ie_a1')$$);
select t.does('admin publishes a document', $$select public.publish_document(t.id('ie_d1_draft'))$$);
select t.does('admin publishes a section', $$select public.publish_area(t.id('ie_a1'))$$);
select t.does('admin publishes a block', $$select public.publish_program_block(t.id('ie_block'))$$);
select t.does('admin takes a block down', $$select public.unpublish_program_block(t.id('ie_block'))$$);
select t.does('admin publishes site text', $$select public.publish_content_block((select id from public.content_blocks where key = 'site.title'))$$);
select t.same('document is published', (select workflow::text from public.documents where id = t.id('ie_d1_draft')), 'published');
select t.same('section is published', (select status::text from public.areas where id = t.id('ie_a1')), 'published');
select t.same('publishing is logged under the admin', (select count(*)::text from public.publish_log where actor = auth.uid()), '4');
select t.does('admin edits a program', $$update public.programs set name = 'x' where code = 'BSFI'$$);
select t.does('admin adds a visit', $$insert into public.visits (program_id, slug, year, level, label) select id, '2029-level-iv', 2029, 'Level IV', 'Level IV visit' from public.programs where code = 'BSIE'$$);
select t.does('admin copies common documents', $$select public.copy_common_documents(t.id('ie_old'), t.id('ie_v'))$$);
select t.does('admin replaces an image', $$update storage.objects set name = 'two.png' where name = 'one.png'$$);
select t.does('admin deletes a document', $$delete from public.documents where id = t.id('ie_d2_draft')$$);
select t.does('admin reads everyone', $$select 1 from public.profiles$$, 9);
select t.does('admin renames someone', $$update public.profiles set full_name = 'New name' where id = t.id('chair')$$);
select t.does('admin changes a role', $$select public.admin_set_role(t.id('chair'), 'task_force')$$);
select t.does('admin assigns sections', $$insert into public.area_members (profile_id, area_id) values (t.id('chair'), t.id('ie_a3'))$$);
select t.does('admin removes an assignment', $$delete from public.area_members where profile_id = t.id('chair')$$);
select t.same('profile has the new role', (select role::text from public.profiles where id = t.id('chair')), 'task_force');
select t.same('new tokens have the new role', t.peek($$select raw_app_meta_data ->> 'role' from auth.users where id = t.id('chair')$$), 'task_force');
rollback;

-- Adding a person: Supabase Auth creates the user, then the admin's token sets the role.
begin;
set local role supabase_auth_admin;
insert into auth.users (id, email, raw_app_meta_data, raw_user_meta_data)
values (t.id('new1'), 'new1@example.test', '{"role":"focal","provider":"ctu-accounts"}', '{"full_name":"New One"}');
insert into auth.users (id, email, raw_app_meta_data) values (t.id('new2'), 'new2@example.test', '{}');
update auth.users set raw_app_meta_data = '{"role":"area_chair","provider":"ctu-accounts"}' where id = t.id('new2');
select t.same('role given at creation: profile made', t.peek($$select email || '/' || full_name from public.profiles where id = t.id('new1')$$), 'new1@example.test/New One');
select t.same('role given right after creation: profile made', t.peek($$select email from public.profiles where id = t.id('new2')$$), 'new2@example.test');
set local role authenticated;
select t.claims('admin');
select t.does('admin sets the first new role', $$select public.admin_set_role(t.id('new1'), 'focal')$$);
select t.does('admin sets the second new role', $$select public.admin_set_role(t.id('new2'), 'area_chair', (select id from public.programs where code = 'BSIE'))$$);
select t.claims('new1');
select t.same('new focal person has their role', public.jwt_role(), 'focal');
select t.claims('new2');
select t.does('new area chair adds a draft', $$insert into public.documents (area_id, title, kind) values (t.id('ie_a1'), 'x', 'supporting')$$);
-- Removing a person: the server deletes the auth user.
set local role supabase_auth_admin;
select t.does('server removes a person', $$delete from auth.users where id = t.id('new1')$$);
select t.same('their profile is gone', t.peek($$select count(*) from public.profiles where id = t.id('new1')$$), '0');
rollback;

-- Focal -------------------------------------------------------------------------------------
begin;
set local role authenticated;
select t.claims('focal');
select t.does('focal edits a section', $$update public.areas set title = 'x' where id = t.id('fi_a1')$$);
select t.does('focal publishes a document', $$select public.publish_document(t.id('ie_d1_draft'))$$);
select t.does('focal publishes a section', $$select public.publish_area(t.id('ie_a1'))$$);
select t.does('focal publishes a block', $$select public.publish_program_block(t.id('home_block'))$$);
select t.does('focal submits site text', $$update public.content_blocks set draft_value = 'x', status = 'draft' where key = 'site.title'$$);
select t.does('focal submits site text for review', $$select public.submit_content_block((select id from public.content_blocks where key = 'site.title'))$$);
select t.does('focal returns a document', $$update public.documents set workflow = 'draft' where id = t.id('ie_d1_draft')$$);
select t.does('focal records the return', $$insert into public.revisions (entity, entity_id, snapshot, action, actor) values ('document', t.id('ie_d1_draft'), '{}', 'returned', auth.uid())$$);
select t.does('focal writes the publish log', $$insert into public.publish_log (entity, entity_id, actor) values ('area', t.id('ie_a1'), auth.uid())$$);
select t.does('focal reads profile revisions', $$select 1 from public.revisions where entity = 'profile'$$);
select t.does('focal replaces an image', $$update storage.objects set name = 'two.png' where name = 'one.png'$$);
select t.denied('focal cannot change roles', $$select public.admin_set_role(t.id('chair'), 'admin')$$, 'P0001');
-- The reviewer's turn on the submitted text.
select t.claims('reviewer');
select t.does('reviewer approves site text', $$select public.review_content_block((select id from public.content_blocks where key = 'site.title'), true)$$);
rollback;

-- Reviewer ----------------------------------------------------------------------------------
begin;
set local role authenticated;
select t.claims('reviewer');
select t.does('reviewer reads every section', $$select 1 from public.areas$$, 7);
select t.does('reviewer reads every document', $$select 1 from public.documents$$, 8);
select t.does('reviewer reads every visit', $$select 1 from public.visits$$, 3);
select t.does('reviewer reads every revision but profiles', $$select 1 from public.revisions$$, 11);
select t.denied('reviewer cannot edit a document', $$update public.documents set title = 'x'$$);
select t.denied('reviewer cannot write revisions', $$insert into public.revisions (entity, entity_id, snapshot, action, actor) values ('area', t.id('ie_a1'), '{}', 'x', auth.uid())$$, '42501');
rollback;

-- Area chair --------------------------------------------------------------------------------
begin;
set local role authenticated;
select t.claims('chair');
select t.does('chair opens a section', $$select 1 from public.areas a join public.visits v on v.id = a.visit_id join public.programs p on p.id = v.program_id where a.id = t.id('ie_a1')$$);
select t.does('chair reads its documents', $$select 1 from public.documents where area_id = t.id('ie_a1')$$, 2);
select t.does('chair reads the section history', $$select 1 from public.revisions where entity_id in (t.id('ie_a1'), t.id('ie_d1_draft'))$$, 2);
select t.does('chair reads their program''s revisions', $$select 1 from public.revisions$$, 5);
select t.does('chair adds a draft', $$insert into public.documents (id, area_id, title, kind, drive_url, status) values (t.id('added'), t.id('ie_a1'), 'x', 'supporting', 'https://drive.google.com/file/d/x', 'linked')$$);
select t.does('chair edits a published document back to draft', $$update public.documents set title = 'y', workflow = 'draft' where id = t.id('ie_d1_pub')$$);
select t.does('chair submits a document', $$select public.submit_document(t.id('added'))$$);
select t.does('chair submits a section', $$select public.submit_area(t.id('ie_a1'))$$);
select t.same('document is in review', (select workflow::text from public.documents where id = t.id('added')), 'in_review');
select t.same('section is in review', (select status::text from public.areas where id = t.id('ie_a1')), 'in_review');
select t.does('chair adds a recommendation', $$insert into public.recommendations (area_id, recommendation) values (t.id('ie_a1'), 'x')$$);
select t.does('chair adds a block', $$insert into public.program_blocks (id, program_id, kind) select t.id('added_block'), id, 'text' from public.programs where code = 'BSIE'$$);
select t.does('chair submits a block', $$select public.submit_program_block(t.id('added_block'))$$);
select t.does('chair uploads an image', $$insert into storage.objects (bucket_id, name) values ('public-images', 'new.png')$$);
select t.does('chair writes their own revision', $$insert into public.revisions (entity, entity_id, snapshot, action, actor) values ('document', t.id('added'), '{}', 'note', auth.uid())$$);
select t.claims('chair_a1');
select t.allowed('one-section chair adds a draft in their section', $$insert into public.documents (area_id, title, kind) values (t.id('ie_a1'), 'x', 'supporting')$$);
select t.allowed('one-section chair submits in their section', $$select public.submit_document(t.id('ie_d1_draft'))$$);
rollback;
begin;
set local role authenticated;
select t.claims('chair_a1');
select t.does('one-section chair submits their section', $$select public.submit_area(t.id('ie_a1'))$$);
rollback;

-- Task force --------------------------------------------------------------------------------
begin;
set local role authenticated;
select t.claims('tf');
select t.does('task force opens a section', $$select 1 from public.areas a join public.visits v on v.id = a.visit_id join public.programs p on p.id = v.program_id where a.id = t.id('ie_a1')$$);
select t.does('task force reads the section history', $$select 1 from public.revisions where entity_id in (t.id('ie_a1'), t.id('ie_d1_draft'))$$, 2);
select t.does('task force adds published links', $$insert into public.documents (area_id, title, kind, drive_url, status, workflow) values (t.id('ie_a1'), 'x', 'supporting', 'https://drive.google.com/file/d/x', 'linked', 'published')$$);
select t.does('task force chooses shown files', $$update public.documents set shown_files = array['file_bbbbbbbbbb'] where id = t.id('ie_d1_draft')$$);
select t.does('task force submits a document', $$select public.submit_document(t.id('ie_d1_draft'))$$);
select t.does('task force publishes a document', $$select public.publish_document(t.id('ie_d1_draft'))$$);
select t.does('task force submits a section', $$select public.submit_area(t.id('ie_a1'))$$);
select t.does('task force publishes a section', $$select public.publish_area(t.id('ie_a1'))$$);
select t.same('section is published by task force', (select status::text from public.areas where id = t.id('ie_a1')), 'published');
select t.does('task force unpublishes a document', $$update public.documents set workflow = 'draft' where id = t.id('ie_d1_draft')$$);
select t.does('task force records it', $$insert into public.revisions (entity, entity_id, snapshot, action, actor) values ('document', t.id('ie_d1_draft'), '{}', 'unpublished', auth.uid())$$);
select t.does('task force adds a recommendation', $$insert into public.recommendations (area_id, recommendation) values (t.id('ie_a2'), 'x')$$);
rollback;

-- Everyone's own name -----------------------------------------------------------------------
begin;
set local role authenticated;
select t.claims(u), t.allowed(u || ' changes own name', $$update public.profiles set full_name = 'Me' where id = auth.uid()$$)
from unnest(array['admin', 'focal', 'reviewer', 'chair', 'tf']) u;
rollback;

-- The server (service role): profile lookup and Drive sync ------------------------------------
begin;
set local role service_role;
select t.claims_service();
select t.does('server finds a profile', $$select 1 from public.profiles where email = 'chair@example.test'$$);
select t.does('server reads assignments', $$select 1 from public.area_members where profile_id = t.id('tf')$$, 2);
select t.does('sync updates a section', $$update public.areas set drive_synced_at = now() where id = t.id('ie_a1')$$);
select t.does('sync adds a document', $$insert into public.documents (area_id, title, kind, source, drive_file_id, drive_url) values (t.id('ie_a1'), 'x', 'supporting', 'drive', 'file_cccccccccc', 'https://drive.google.com/file/d/x')$$);
select t.does('sync archives a published document', $$update public.documents set drive_missing = true, workflow = 'archived' where id = t.id('ie_d1_pub')$$);
select t.does('sync logs its run', $$insert into public.drive_sync_runs (visit_id, trigger, actor) values (t.id('ie_v'), 'manual', t.id('admin'))$$);
rollback;

-- Staff of a program that is still a draft (BSFI here) -----------------------------------------
begin;
insert into public.area_members (profile_id, area_id) values (t.id('tf'), t.id('fi_a1'));
set local role authenticated;
select t.claims('chair_fi');
select t.does('chair reads their draft program', $$select 1 from public.programs where code = 'BSFI'$$);
select t.does('chair opens a section of a draft program', $$select 1 from public.areas a join public.visits v on v.id = a.visit_id join public.programs p on p.id = v.program_id where a.id = t.id('fi_a1')$$);
select t.claims('tf');
select t.does('task force reads the draft program of their section', $$select 1 from public.programs where code = 'BSFI'$$);
select t.claims('reviewer');
select t.does('reviewer reads every program', $$select 1 from public.programs$$, 2);
rollback;
