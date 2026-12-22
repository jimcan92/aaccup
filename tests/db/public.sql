-- The public site on the final schema: anonymous visitors and the published_* functions.

begin;
set local role anon;
select t.claims_anon();
select t.denied('anon cannot read ' || c.relname, format('select 1 from public.%I', c.relname), '42501')
from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm') order by c.relname;

select t.allowed('program cards: the published program only', $$select 1 from public.published_programs()$$);
select t.same('program card is BSIE', (select string_agg(code, ',') from public.published_programs()), 'BSIE');
select t.same('dossier opens', public.published_dossier('bsie') #>> '{program,code}', 'BSIE');
select t.same('dossier has the published sections', jsonb_array_length(public.published_dossier('bsie') -> 'sections')::text, '2');
select t.same('dossier has the published document',
	(select string_agg(d ->> 'title', ',') from jsonb_array_elements(public.published_dossier('bsie') -> 'sections') s, jsonb_array_elements(s -> 'documents') d), 'ie_d2_pub');
select t.same('dossier has its recommendation',
	(select string_agg(r ->> 'recommendation', ',') from jsonb_array_elements(public.published_dossier('bsie') -> 'sections') s, jsonb_array_elements(s -> 'recommendations') r), 'IE');
select t.same('draft visit is not returned', public.published_dossier('bsie', '2022-level-ii')::text, null);
select t.same('draft program has no dossier', public.published_dossier('bsfi')::text, null);
select t.same('program page has the live block', public.published_program_page('bsie') #>> '{0,content,title}', 'ie_block_live');
select t.same('program page has only the live block', jsonb_array_length(public.published_program_page('bsie'))::text, '1');
select t.same('draft program has no page', public.published_program_page('bsfi')::text, '[]');
select t.same('home page has its block', public.published_site_page() #>> '{0,content,title}', 'home_block');
select t.ok('site text opens', (select count(*) > 10 from public.published_content()));

select t.same('folder document of a published program',
	(select drive_url || ' ' || shown_files::text from public.published_folder_document(t.id('ie_d2_pub'))),
	'https://drive.google.com/drive/folders/ie_d2_pub_0000000000 {file_aaaaaaaaaa}');
select t.allowed('folder document closed: ' || why, format('select 1 from public.published_folder_document(%L)', t.id(doc)), 0)
from (values
	('ie_d2_draft', 'draft document'), ('ie_d1_pub', 'draft section'), ('ie_old_d', 'draft visit'),
	('fi_d1_pub', 'draft program'), ('nothing', 'unknown id')
) x (doc, why);

select t.denied('anon cannot call ' || f, 'select public.' || f, '42501')
from unnest(array[
	$$admin_set_role(t.id('chair'), 'admin')$$, $$submit_area(t.id('ie_a1'))$$, $$publish_area(t.id('ie_a1'))$$,
	$$submit_document(t.id('ie_d1_draft'))$$, $$publish_document(t.id('ie_d1_draft'))$$,
	$$submit_content_block(t.id('x'))$$, $$review_content_block(t.id('x'), true)$$, $$publish_content_block(t.id('x'))$$,
	$$submit_program_block(t.id('ie_block'))$$, $$publish_program_block(t.id('ie_block'))$$, $$unpublish_program_block(t.id('ie_block'))$$,
	$$copy_common_documents(t.id('ie_old'), t.id('ie_v'))$$, $$is_own_revision('area', t.id('ie_a1'))$$
]) f;
select t.allowed('anon still sees public images', $$select 1 from storage.objects$$);
select t.denied('anon cannot upload', $$insert into storage.objects (bucket_id, name) values ('public-images', 'x')$$, '42501');
rollback;

-- Anything new that anon can call must be added here on purpose.
select t.same('security definer functions open to anon',
	(select string_agg(p.proname, ' ' order by p.proname) from pg_proc p
		where p.pronamespace = 'public'::regnamespace and p.prosecdef and has_function_privilege('anon', p.oid, 'execute')),
	'is_area_member jwt_area_id jwt_program_id jwt_role published_content published_dossier published_folder_document published_program_page published_programs published_site_page');
select t.same('tables open to anon',
	(select string_agg(c.relname, ' ') from pg_class c
		where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm')
			and has_table_privilege('anon', c.oid, 'select, insert, update, delete, truncate, references, trigger')), null);
