import { redirect } from '@sveltejs/kit';
import { endStaffSession, ssoLogoutUrl } from '#lib/server/sso.js';
import type { RequestHandler } from './$types';

/**
 * Ends the AACCUP session, then hands over to CTU Accounts to end the shared one. Open to anyone:
 * a person taken off the list must still be able to sign out. SvelteKit rejects cross-site form posts.
 */
export const POST: RequestHandler = async ({ cookies }) => {
	await endStaffSession(cookies);
	const url = ssoLogoutUrl();
	redirect(303, url, { external: [new URL(url).origin] });
};
