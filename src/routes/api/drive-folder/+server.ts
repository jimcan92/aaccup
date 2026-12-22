import { error } from '@sveltejs/kit';
import { driveFolderId } from '#lib/drive-url.js';
import { driveConfigured, isFolder, isFolderPath, listFolder } from '#lib/server/drive.js';
import { isShownPath, levelRule } from '#lib/shown-files.js';
import { supabaseAnon } from '#lib/server/sso.js';
import type { FolderEntry } from '#lib/data/types.js';
import type { RequestHandler } from './$types';

export const prerender = false;


const ID = /^[\w-]{10,}$/;

/** What FolderListing sends. The last two mean something only with ?preview=1. */
const PARAMS = ['doc', 'path', 'preview', 'all', 'shown'];
const PREVIEW_PARAMS = ['all', 'shown'];

/** A published folder document. Empty unless its section, visit and program are published too. */
async function publishedFolder(doc: string): Promise<FolderRow | null> {
	const { data, error: failure } = await supabaseAnon()!.rpc('published_folder_document', { p_id: doc }).maybeSingle();
	if (failure) {
		console.error('drive folder: published_folder_document failed', failure.message);
		error(502, 'Could not read the folder document');
	}
	return data as FolderRow | null;
}

type FolderRow = { drive_url: string | null; shown_files: string[] | null };

/**
 * Contents of a published folder document, one level at a time, for the in-page folder browser.
 * ?doc=<document id> names the published document; ?path= (optional) leads to a subfolder inside it.
 * Only folders inside a published document can be listed, so this never exposes the rest of the
 * service account's Drive. With ?preview=1 a signed-in staff member (resolved by the hook) can
 * list an unpublished folder document too, for review before publishing; that answer is not cached.
 * A document's shown_files narrows each level to the chosen items and the folders leading to
 * them (see shown-files.ts); ?all=1 lifts that for staff, so the file picker in admin sees everything.
 * Any other parameter is refused: each distinct address is its own CDN cache entry, so made-up
 * parameters would send every request to Drive.
 */
export const GET: RequestHandler = async ({ url, locals }) => {
	const names = [...url.searchParams.keys()];
	const preview = url.searchParams.get('preview');
	if (
		new Set(names).size !== names.length ||
		!names.every((name) => PARAMS.includes(name) && (preview === '1' || !PREVIEW_PARAMS.includes(name))) ||
		(preview !== null && preview !== '1')
	) {
		error(400, 'Bad request');
	}
	// Preview answers are never cached, so only staff may ask for one.
	if (preview === '1' && !locals.staff) error(401, 'Sign in first.');

	const doc = url.searchParams.get('doc') ?? '';
	// ?path=<id>,<id>,… : the subfolder chain from the document's folder down to the one to list.
	const path = (url.searchParams.get('path') ?? '').split(',').filter(Boolean);
	if (!/^[0-9a-f-]{36}$/i.test(doc) || path.length > 8 || !path.every((id) => ID.test(id))) error(400, 'Bad request');

	const staffDb = preview === '1' && locals.staff ? locals.supabase : null;
	const staffPreview = !!staffDb;
	if (!supabaseAnon() || !driveConfigured()) error(503, 'Drive is not configured');

	// Staff: row-level security returns what this person may see. Everyone else, and staff looking at
	// a published document outside their own sections: the published documents only.
	const { data: staffRow } = staffDb
		? await staffDb.from('documents').select('drive_url, shown_files').eq('id', doc).maybeSingle<FolderRow>()
		: { data: null };
	const row = staffRow ?? (await publishedFolder(doc));
	const root = driveFolderId(row?.drive_url ?? undefined);
	if (!root) error(404, 'Folder not found');

	// Only for someone who may see the document itself, not for the published fallback.
	const everything = !!staffRow && url.searchParams.get('all') === '1';
	// Staff reviewing a choice before saving it: ?shown=<path>,<path>… (or ?shown=* for the whole folder).
	const draft = staffRow ? url.searchParams.get('shown') : null;
	const chosen = draft === null ? row?.shown_files : draft === '*' ? null : draft.split(',').filter(isShownPath);
	const rule = levelRule(everything ? null : chosen, path);
	// A subfolder that was not chosen, and holds nothing chosen, stays closed too.
	if (rule.kind === 'closed') error(404, 'Folder not found');

	const folder = path.at(-1) ?? root;
	try {
		if (path.length && !(await isFolderPath(root, path))) error(404, 'Folder not found');
		const listed = await listFolder(folder, { checkAccess: true });
		const items = rule.kind === 'some' ? listed.filter((item) => rule.ids.has(item.targetId ?? item.id)) : listed;
		// Chosen items that are no longer here (deleted, moved out, or unshared from the sync account):
		// say so instead of showing an empty folder.
		const present = new Set(listed.map((item) => item.targetId ?? item.id));
		const gone = rule.kind === 'some' ? [...rule.ids].filter((id) => !present.has(id)) : [];
		const entries: FolderEntry[] = items.map((item) => ({
			id: item.targetId ?? item.id,
			name: item.name,
			folder: isFolder(item),
			mimeType: item.mimeType,
			modified: item.modifiedTime.slice(0, 10),
			url: item.webViewLink,
			shared: item.isPublic
		}));
		for (const id of gone) entries.push({ id, name: '', folder: false, mimeType: '', modified: '', url: '', shared: null, missing: true });
		return Response.json(entries, {
			headers: { 'cache-control': staffPreview ? 'private, no-store' : 'public, s-maxage=60, stale-while-revalidate=300' }
		});
	} catch (err) {
		if ((err as { status?: number }).status) throw err;
		error(502, 'Could not read the Drive folder');
	}
};
