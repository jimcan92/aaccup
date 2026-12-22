import { error, fail } from '@sveltejs/kit';
import type { SupabaseClient } from '@supabase/supabase-js';
import { logError } from '#lib/server/admin.js';
import { STAFF_ROLES, supabaseService, type StaffRole } from '#lib/server/sso.js';
import type { Actions, PageServerLoad } from './$types';

export const prerender = false;

function requireAdmin(locals: App.Locals) {
	if (locals.staff?.role !== 'admin' || !locals.supabase) {
		error(403, 'Only an AACCUP admin can manage people.');
	}
	return { staff: locals.staff, supabase: locals.supabase };
}

type ParsedRole = { role: StaffRole; programId: string | null; areaId: string | null; areas: string[] };

function readRole(form: FormData): ParsedRole | string {
	const role = String(form.get('role') ?? '') as StaffRole;
	const programId = String(form.get('program_id') ?? '') || null;
	const areaId = String(form.get('area_id') ?? '') || null;
	const areas = [...new Set(form.getAll('areas').map(String).filter((id) => /^[0-9a-f-]{36}$/i.test(id)))];

	if (!STAFF_ROLES.includes(role)) return 'Choose a role.';
	if (role === 'area_chair' && !programId) return 'An area chair needs a program.';
	if (role === 'task_force' && areas.length === 0) return 'Choose at least one section for a task force member.';
	if (role === 'area_chair') return { role, programId, areaId, areas: [] };
	return { role, programId: null, areaId: null, areas: role === 'task_force' ? areas : [] };
}

/** Makes the person's section assignments exactly `areas` (none unless they are task force). */
async function setAreas(supabase: SupabaseClient, profileId: string, areas: string[]): Promise<string | null> {
	// Not task force: clear any old assignments, best effort. Leftover rows grant nothing,
	// since is_area_member() also requires the task_force role.
	if (areas.length === 0) {
		await supabase.from('area_members').delete().eq('profile_id', profileId);
		return null;
	}
	const { data: current, error: readError } = await supabase.from('area_members').select('area_id').eq('profile_id', profileId);
	if (readError) return logError('people sections read', readError);
	const have = new Set((current ?? []).map((row) => row.area_id as string));
	const drop = [...have].filter((id) => !areas.includes(id));
	const add = areas.filter((id) => !have.has(id));
	if (drop.length) {
		const { error } = await supabase.from('area_members').delete().eq('profile_id', profileId).in('area_id', drop);
		if (error) return logError('people sections save', error);
	}
	if (add.length) {
		const { error } = await supabase.from('area_members').insert(add.map((area_id) => ({ profile_id: profileId, area_id })));
		if (error) return logError('people sections save', error);
	}
	return null;
}

export const load: PageServerLoad = async ({ locals }) => {
	const { supabase } = requireAdmin(locals);

	const [people, programs, areas, members] = await Promise.all([
		supabase
			.from('profiles')
			.select('id, email, full_name, role, program_id, area_id, created_at')
			.order('role')
			.order('full_name'),
		supabase.from('programs').select('id, code, name').order('code'),
		// Area chairs can be limited to one section, and task force members get any number of
		// sections, of each program's active visit.
		supabase
			.from('areas')
			.select('id, program_id, kind, number, title, visits!inner(status)')
			.eq('visits.status', 'active')
			.order('sort_order'),
		supabase.from('area_members').select('profile_id, area_id')
	]);

	const assigned = new Map<string, string[]>();
	for (const row of members.data ?? []) assigned.set(row.profile_id, [...(assigned.get(row.profile_id) ?? []), row.area_id]);

	return {
		people: (people.data ?? []).map((person) => ({ ...person, areas: assigned.get(person.id) ?? [] })),
		programs: programs.data ?? [],
		areas: (areas.data ?? []).map(({ id, program_id, kind, number, title }) => ({
			id,
			program_id,
			label: kind === 'previous' && number ? `Area ${number} · ${title}` : title
		})),
		error: people.error ? logError('people list', people.error) : null
	};
};

export const actions: Actions = {
	add: async ({ request, locals }) => {
		const { supabase } = requireAdmin(locals);
		const service = supabaseService();
		if (!service) return fail(500, { message: 'The service-role key is not configured.' });

		const form = await request.formData();
		const email = String(form.get('email') ?? '').trim().toLowerCase();
		const fullName = String(form.get('full_name') ?? '').trim();
		const parsed = readRole(form);

		if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return fail(400, { message: 'Enter a valid email address.', email, fullName });
		if (typeof parsed === 'string') return fail(400, { message: parsed, email, fullName });

		const { data: existing } = await supabase.from('profiles').select('id').eq('email', email).maybeSingle();
		if (existing) return fail(400, { message: `${email} is already on the list.`, email, fullName });

		// The auth user is only an identity anchor for RLS; people sign in through CTU Accounts.
		const { data: created, error: createError } = await service.auth.admin.createUser({
			email,
			email_confirm: true,
			user_metadata: { full_name: fullName },
			app_metadata: { role: parsed.role, program_id: parsed.programId, area_id: parsed.areaId, provider: 'ctu-accounts' }
		});
		if (createError || !created.user) {
			if (createError) logError('people add', createError);
			return fail(400, { message: 'Could not add this person.', email, fullName });
		}

		const { error: roleError } = await supabase.rpc('admin_set_role', {
			p_user: created.user.id,
			p_role: parsed.role,
			p_program_id: parsed.programId,
			p_area_id: parsed.areaId
		});
		if (roleError) return fail(400, { message: logError('people add role', roleError), email, fullName });

		const areasError = await setAreas(supabase, created.user.id, parsed.areas);
		if (areasError) return fail(400, { message: areasError, email, fullName });

		if (fullName) {
			await supabase.from('profiles').update({ full_name: fullName }).eq('id', created.user.id);
		}

		return { message: `${email} can now sign in with CTU Accounts.` };
	},

	role: async ({ request, locals }) => {
		const { staff, supabase } = requireAdmin(locals);
		const form = await request.formData();
		const id = String(form.get('id') ?? '');
		const parsed = readRole(form);

		if (typeof parsed === 'string') return fail(400, { message: parsed });
		if (id === staff.id && parsed.role !== 'admin') {
			return fail(400, { message: 'You cannot remove your own admin role. Ask another admin.' });
		}

		const { error: roleError } = await supabase.rpc('admin_set_role', {
			p_user: id,
			p_role: parsed.role,
			p_program_id: parsed.programId,
			p_area_id: parsed.areaId
		});
		if (roleError) return fail(400, { message: logError('people role', roleError) });

		const areasError = await setAreas(supabase, id, parsed.areas);
		if (areasError) return fail(400, { message: areasError });

		return { message: 'Role updated.' };
	},

	remove: async ({ request, locals }) => {
		const { staff } = requireAdmin(locals);
		const service = supabaseService();
		if (!service) return fail(500, { message: 'The service-role key is not configured.' });

		const id = String((await request.formData()).get('id') ?? '');
		if (id === staff.id) return fail(400, { message: 'You cannot remove yourself.' });

		// Deleting the auth user cascades to the profile; revisions keep their history with a null actor.
		const { error: deleteError } = await service.auth.admin.deleteUser(id);
		if (deleteError) return fail(400, { message: logError('people remove', deleteError) });

		return { message: 'Removed. Their CTU account no longer opens the AACCUP Desk.' };
	}
};
