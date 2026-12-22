import type { Handle } from '@sveltejs/kit/hooks';
import { building } from '$app/env';

import {
	clearStaffSession,
	findStaffProfile,
	getSsoUser,
	supabaseAnon,
	supabaseAsStaff
} from '#lib/server/sso.js';

export const handle: Handle = async ({ event, resolve }) => {
	event.locals.supabase = supabaseAnon();
	event.locals.ssoUser = null;
	event.locals.staff = null;

	// Only the admin and the draft preview need to know who is signing in.
	// Public pages stay anonymous and cacheable.
	// Nothing is signed in at build time, and prerendered pages must not read search params.
	const needsStaff =
		!building &&
		(event.url.pathname.startsWith('/admin') || event.url.searchParams.get('preview') === '1');

	// Signing out needs only the cookie. Resolving staff first could issue a new session just to end
	// it, or drop the cookie before its session is revoked.
	if (needsStaff && event.url.pathname !== '/admin/logout') {
		const ssoUser = await getSsoUser(event.request, event.cookies);
		event.locals.ssoUser = ssoUser;

		let listed = false;
		if (ssoUser) {
			const profile = await findStaffProfile(ssoUser.email);
			listed = !!profile;
			const client = profile ? await supabaseAsStaff(profile, event.cookies) : null;

			if (profile && client) {
				event.locals.staff = profile;
				event.locals.supabase = client;
			}
		}

		// Signed out of CTU Accounts or removed from the list: drop the staff session too. Not when a
		// listed person's session could not be issued: a parallel request may just have saved a good one.
		if (!listed) clearStaffSession(event.cookies);
	}

	const response = await resolve(event, {
		filterSerializedResponseHeaders: (name) => name === 'content-range'
	});

	// Only this site may frame its pages (the admin previews do); the rest are browser hardening.
	response.headers.set('X-Frame-Options', 'SAMEORIGIN');
	response.headers.set('Content-Security-Policy', "frame-ancestors 'self'");
	response.headers.set('X-Content-Type-Options', 'nosniff');
	response.headers.set('Referrer-Policy', 'strict-origin-when-cross-origin');
	response.headers.set('Permissions-Policy', 'camera=(), microphone=(), geolocation=()');

	// These responses may set or clear a staff cookie, so a shared cache must never keep them,
	// whatever the page asked for. A route's own "private" policy (the avatar) is already safe.
	if (needsStaff && !response.headers.get('cache-control')?.startsWith('private')) {
		response.headers.set('cache-control', 'private, no-store');
	}
	return response;
};
