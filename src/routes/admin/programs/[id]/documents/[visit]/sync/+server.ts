import { error, json } from '@sveltejs/kit';
import { requireStaff } from '#lib/server/admin.js';
import { driveConfigured } from '#lib/server/drive.js';
import { finishVisitSync, startVisitSync, summary, syncVisitSection, type SyncTotals } from '#lib/server/drive-sync.js';
import type { RequestHandler } from './$types';

export const prerender = false;

type Body =
	| { step: 'start' }
	| { step: 'section'; area: string }
	| { step: 'finish'; started: string; totals: SyncTotals };

const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const COUNTS = ['added', 'updated', 'missing', 'notPublic', 'emptyFolders'] as const;

/** The totals the browser sends back at the end: whole numbers and short messages only. */
function readTotals(value: unknown): SyncTotals | null {
	if (!value || typeof value !== 'object') return null;
	const raw = value as Record<string, unknown>;
	const count = (name: string) => {
		const number = raw[name];
		return typeof number === 'number' && Number.isInteger(number) && number >= 0 && number <= 100_000 ? number : null;
	};
	const counts = COUNTS.map(count);
	const errors = raw.errors;
	if (counts.includes(null) || !Array.isArray(errors) || errors.length > 500) return null;
	if (!errors.every((item) => typeof item === 'string')) return null;
	const [added, updated, missing, notPublic, emptyFolders] = counts as number[];
	return { added, updated, missing, notPublic, emptyFolders, errors: errors.map((item) => (item as string).slice(0, 500)) };
}

/** The request body in one of its three shapes, or null when it is anything else. */
function readBody(value: unknown): Body | null {
	if (!value || typeof value !== 'object') return null;
	const raw = value as Record<string, unknown>;
	if (raw.step === 'start') return { step: 'start' };
	if (raw.step === 'section') return typeof raw.area === 'string' && UUID.test(raw.area) ? { step: 'section', area: raw.area } : null;
	if (raw.step === 'finish') {
		const totals = readTotals(raw.totals);
		const started = typeof raw.started === 'string' && raw.started.length <= 40 ? Date.parse(raw.started) : NaN;
		// A day either way: the time comes from the browser's clock, which may be off.
		if (!totals || !Number.isFinite(started) || Math.abs(started - Date.now()) > 86_400_000) return null;
		return { step: 'finish', started: new Date(started).toISOString(), totals };
	}
	return null;
}

/**
 * Manual Drive sync in steps, so the admin sees progress: start (match folders, list sections),
 * section (one at a time), finish (log the run). Admin and focal only, like the Sync now action.
 */
export const POST: RequestHandler = async ({ locals, params, request }) => {
	const { staff } = requireStaff(locals, ['admin', 'focal']);
	if (!driveConfigured()) error(400, 'Google Drive is not configured on this deployment (GOOGLE_SERVICE_ACCOUNT_JSON).');

	let payload: unknown;
	try {
		payload = await request.json();
	} catch {
		error(400, 'The request is not valid JSON.');
	}
	const body = readBody(payload);
	if (!body) error(400, 'The request is not a valid sync step.');
	if (!UUID.test(params.visit)) error(400, 'Unknown visit.');

	if (body.step === 'start') return json(await startVisitSync(params.visit));
	if (body.step === 'section') return json(await syncVisitSection(params.visit, body.area));
	await finishVisitSync(params.visit, staff.id, body.started, body.totals);
	return json({ message: summary(body.totals) });
};
