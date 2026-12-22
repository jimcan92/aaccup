-- Synthetic data, loaded on the schema before the hardening so the migrations also run over rows.
-- BSIE is published, BSFI is a draft program whose own rows are published.

update public.programs set status = 'draft' where code = 'BSFI';

insert into public.visits (id, program_id, slug, year, level, label, status, workflow)
select t.id(v.name), p.id, v.slug, v.year, 'Level III', 'Level III visit', v.status::public.visit_status, v.workflow::public.workflow_status
from (values
	('ie_v', 'BSIE', '2026-level-iii', 2026, 'active', 'published'),
	('ie_old', 'BSIE', '2022-level-ii', 2022, 'archived', 'draft'),
	('fi_v', 'BSFI', '2026-level-iii', 2026, 'active', 'published')
) v (name, code, slug, year, status, workflow)
join public.programs p on p.code = v.code;

insert into public.areas (id, visit_id, kind, number, slug, title, status)
select t.id(a.name), t.id(a.visit), a.kind, a.number, a.slug, a.name, a.status::public.workflow_status
from (values
	('ie_common', 'ie_v', 'common', null, 'common', 'published'),
	('ie_a1', 'ie_v', 'current', 1, 'instruction', 'draft'),
	('ie_a2', 'ie_v', 'current', 2, 'extension', 'published'),
	('ie_a3', 'ie_v', 'current', 3, 'linkages', 'draft'),
	('ie_old_a', 'ie_old', 'common', null, 'common', 'published'),
	('fi_a1', 'fi_v', 'current', 1, 'instruction', 'published'),
	('fi_a2', 'fi_v', 'current', 2, 'extension', 'draft')
) a (name, visit, kind, number, slug, status);

insert into public.documents (id, area_id, title, kind, format, drive_url, status, workflow, shown_files)
select t.id(d.name), t.id(d.area), d.name, 'supporting', 'folder',
	'https://drive.google.com/drive/folders/' || d.name || '_0000000000', 'linked', d.workflow::public.workflow_status, d.shown
from (values
	('ie_d1_draft', 'ie_a1', 'draft', null),
	('ie_d1_pub', 'ie_a1', 'published', null),
	('ie_d2_draft', 'ie_a2', 'draft', null),
	('ie_d2_pub', 'ie_a2', 'published', array['file_aaaaaaaaaa']),
	('ie_d3_draft', 'ie_a3', 'draft', null),
	('ie_old_d', 'ie_old_a', 'published', null),
	('fi_d1_pub', 'fi_a1', 'published', null),
	('fi_d2_draft', 'fi_a2', 'draft', null)
) d (name, area, workflow, shown);

insert into public.recommendations (id, area_id, recommendation)
values (t.id('ie_r2'), t.id('ie_a2'), 'IE'), (t.id('fi_r1'), t.id('fi_a1'), 'FI');

insert into public.program_blocks (id, program_id, kind, draft, published, status)
select t.id(b.name), (select id from public.programs where code = b.code), 'text',
	jsonb_build_object('title', b.name), case when b.live then jsonb_build_object('title', b.name) end,
	(case when b.live then 'published' else 'draft' end)::public.workflow_status
from (values
	('ie_block', 'BSIE', false), ('ie_block_live', 'BSIE', true),
	('fi_block', 'BSFI', true), ('home_block', null, true)
) b (name, code, live);

-- People: created like the server does, then given their program, section and assignments.
insert into auth.users (id, email, raw_app_meta_data, raw_user_meta_data)
select t.id(u.name), u.name || '@example.test',
	jsonb_strip_nulls(jsonb_build_object('role', u.role, 'program_id', p.id, 'area_id', t.id(u.area), 'provider', 'ctu-accounts')),
	jsonb_build_object('full_name', u.name)
from (values
	('admin', 'admin', null, null),
	('admin2', 'admin', null, null),
	('focal', 'focal', null, null),
	('reviewer', 'reviewer', null, null),
	('chair', 'area_chair', 'BSIE', null),
	('chair_a1', 'area_chair', 'BSIE', 'ie_a1'),
	('chair_none', 'area_chair', null, null),
	('chair_fi', 'area_chair', 'BSFI', null),
	('tf', 'task_force', null, null)
) u (name, role, code, area)
left join public.programs p on p.code = u.code;

update public.profiles p
set role = (u.raw_app_meta_data ->> 'role')::public.user_role,
	program_id = (u.raw_app_meta_data ->> 'program_id')::uuid,
	area_id = (u.raw_app_meta_data ->> 'area_id')::uuid
from auth.users u where u.id = p.id;

insert into public.area_members (profile_id, area_id) values (t.id('tf'), t.id('ie_a1')), (t.id('tf'), t.id('ie_a2'));

insert into public.revisions (entity, entity_id, snapshot, action, actor)
select r.entity, t.id(r.name), jsonb_build_object('title', r.name), 'submitted', t.id('focal')
from (values
	('area', 'ie_a1'), ('area', 'ie_a3'), ('area', 'fi_a1'),
	('document', 'ie_d1_draft'), ('document', 'ie_d3_draft'), ('document', 'fi_d1_pub'),
	('program_block', 'ie_block'), ('program_block', 'fi_block'), ('program_block', 'home_block'),
	('content_block', 'some_text'), ('visit', 'ie_v'), ('profile', 'focal')
) r (entity, name);

insert into public.publish_log (entity, entity_id, summary, actor)
values ('document', t.id('ie_d2_pub'), 'ie_d2_pub', t.id('focal'));

insert into storage.objects (bucket_id, name) values ('public-images', 'one.png');
