import { logError, requireStaff } from '#lib/server/admin.js';
import type { RequestHandler } from './$types';

const MAX_BYTES = 5 * 1024 * 1024;

/** What the public-images bucket accepts, with the extension each file is stored under. */
const EXTENSIONS = new Map([
	['image/jpeg', 'jpg'],
	['image/png', 'png'],
	['image/webp', 'webp'],
	['image/avif', 'avif']
]);

export const POST: RequestHandler = async ({ request, locals }) => {
	// The same roles the storage policy lets upload images.
	requireStaff(locals, ['admin', 'focal', 'area_chair']);
	if (!locals.supabase) {
		return Response.json({ error: 'Supabase is not configured.' }, { status: 500 });
	}

	const form = await request.formData();
	const file = form.get('file');

	if (!(file instanceof File)) {
		return Response.json({ error: 'No image file received.' }, { status: 400 });
	}

	const extension = EXTENSIONS.get(file.type);
	if (!extension) {
		return Response.json({ error: 'Only JPG, PNG, WebP and AVIF images are allowed.' }, { status: 400 });
	}

	if (file.size > MAX_BYTES) {
		return Response.json({ error: 'The image must be smaller than 5 MB.' }, { status: 400 });
	}

	// Optional folder, e.g. programs/<program-id>; letters, digits, dashes and slashes only.
	const folder = String(form.get('folder') ?? 'carousel').replace(/[^a-z0-9/-]/gi, '').replace(/^\/+|\/+$/g, '') || 'carousel';
	const path = `${folder}/${crypto.randomUUID()}.${extension}`;

	const { error } = await locals.supabase.storage
		.from('public-images')
		.upload(path, file, { contentType: file.type, upsert: false });

	if (error) {
		return Response.json({ error: logError('image upload', error) }, { status: 400 });
	}

	const {
		data: { publicUrl }
	} = locals.supabase.storage.from('public-images').getPublicUrl(path);

	return Response.json({ url: publicUrl, path });
};
