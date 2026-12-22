-- After part 2 and before the public table reads are closed: the older app is still deployed and
-- its /api/drive-folder reads documents as an anonymous visitor.

begin;
set local role anon;
select t.claims_anon();
select t.allowed('older app reads a published folder document', $$select drive_url, shown_files from public.documents where id = t.id('ie_d2_pub')$$);
select t.denied('older app cannot read a draft', $$select drive_url, shown_files from public.documents where id = t.id('ie_d1_draft')$$);
select t.allowed('new app''s function is already there', $$select 1 from public.published_folder_document(t.id('ie_d2_pub'))$$);
select t.allowed('anonymous revision read: empty, no error', $$select 1 from public.revisions$$, 0);
select t.allowed('anonymous profile read: empty, no error', $$select 1 from public.profiles$$, 0);
rollback;
