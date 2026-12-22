import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import { dev } from '$app/env';

import {
	ACCOUNTS_URL,
	SUPABASE_SERVICE_ROLE_KEY,
	AACCUP_DEV_SSO_EMAIL
} from '$app/env/private';

import { PUBLIC_SUPABASE_URL, PUBLIC_SUPABASE_ANON_KEY } from '$app/env/public';

/**
 * CTU Accounts single sign-on bridge.
 *
 * 1. The browser sends the shared `ctu.session_token` cookie (scoped to .ctu-moalboal.online).
 * 2. We forward only the CTU cookies to Accounts' Better Auth `get-session` endpoint.
 * 3. The SSO email must match a row in `profiles` that an AACCUP admin added.
 * 4. Supabase Auth issues a short-lived session for that profile (see "Staff sessions" below),
 *    so the existing RLS policies, workflow RPCs and area-chair limits apply unchanged.
 */

export const STAFF_ROLES = ['admin', 'focal', 'reviewer', 'area_chair', 'task_force'] as const;
export type StaffRole = (typeof STAFF_ROLES)[number];

export type SsoUser = { id: string; email: string; name: string; image: string | null };

export type StaffProfile = {
	id: string;
	email: string;
	full_name: string | null;
	role: StaffRole;
	program_id: string | null;
	area_id: string | null;
	/** Task force only: the sections (areas) assigned to them, across programs. */
	areas: { id: string; program_id: string }[];
};

export function accountsUrl(): string {
	return (ACCOUNTS_URL || 'https://accounts.ctu-moalboal.online').replace(/\/$/, '');
}

export function ssoLoginUrl(returnTo: string): string {
	return `${accountsUrl()}/login?callbackUrl=${encodeURIComponent(returnTo)}`;
}

export function ssoLogoutUrl(): string {
	return `${accountsUrl()}/logout`;
}

/** Only CTU session cookies leave this site; Supabase or other cookies are never forwarded. */
function ctuCookies(cookieHeader: string | null): string {
	if (!cookieHeader) return '';

	return cookieHeader.split(';').map((part) => part.trim()).filter((part) => (/^(__Secure-)?ctu\./).test(part)).join('; ');
}

/**
 * The Accounts round trip is the slowest part of an admin request, so a confirmed SSO
 * identity is remembered for a short time in a signed httpOnly cookie. The cache is bound
 * to the current CTU session token: signing out of CTU Accounts (which clears that cookie)
 * or switching accounts invalidates it at once. Only a session revoked remotely in Accounts
 * can stay valid here for up to SSO_CACHE_SECONDS. AACCUP access itself (the profile) is
 * still checked on every request.
 */
const SSO_CACHE_COOKIE = 'aaccup_sso';
const SSO_CACHE_SECONDS = 120;

type SsoCache = SsoUser & { tok: string; exp: number };

const textEncoder = new TextEncoder();
const toB64url = (bytes: ArrayBuffer | Uint8Array) => {
	let binary = '';
	for (const byte of new Uint8Array(bytes)) binary += String.fromCharCode(byte);
	return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
};
const fromB64url = (value: string) => atob(value.replace(/-/g, '+').replace(/_/g, '/'));

let cacheKey: Promise<CryptoKey> | null = null;

/** HMAC key derived from the service-role key, so no extra secret is needed. */
function signingKey(): Promise<CryptoKey> | null {
	const secret = SUPABASE_SERVICE_ROLE_KEY;
	if (!secret) return null;
	cacheKey ??= crypto.subtle
		.digest('SHA-256', textEncoder.encode(`aaccup-sso-cache|${secret}`))
		.then((raw) => crypto.subtle.importKey('raw', raw, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign', 'verify']));
	return cacheKey;
}

/** A short fingerprint of the CTU session token, so the cache follows that exact session. */
async function sessionFingerprint(cookieHeader: string): Promise<string | null> {
	const token = cookieHeader.split('; ').find((part) => (/^(__Secure-)?ctu\.session_token=/).test(part));

	if (!token) return null;
	return toB64url(await crypto.subtle.digest('SHA-256', textEncoder.encode(token))).slice(0, 32);
}

async function readSsoCache(cookies: Cookies, fingerprint: string): Promise<SsoUser | null> {
	const raw = cookies.get(SSO_CACHE_COOKIE);
	const key = signingKey();
	if (!raw || !key) return null;

	try {
		const [body, signature] = raw.split('.');
		const valid = await crypto.subtle.verify(
			'HMAC',
			await key,
			Uint8Array.from(fromB64url(signature), (c) => c.charCodeAt(0)),
			textEncoder.encode(body)
		);
		if (!valid) return null;

		const cache = JSON.parse(fromB64url(body)) as SsoCache;
		if (cache.tok !== fingerprint || cache.exp < Math.floor(Date.now() / 1000)) return null;
		return { id: cache.id, email: cache.email, name: cache.name, image: cache.image };
	} catch {
		return null;
	}
}

async function writeSsoCache(cookies: Cookies, user: SsoUser, fingerprint: string) {
	const key = signingKey();
	if (!key) return;
	const cache: SsoCache = { ...user, tok: fingerprint, exp: Math.floor(Date.now() / 1000) + SSO_CACHE_SECONDS };
	const body = toB64url(textEncoder.encode(JSON.stringify(cache)));
	const signature = toB64url(await crypto.subtle.sign('HMAC', await key, textEncoder.encode(body)));
	cookies.set(SSO_CACHE_COOKIE, `${body}.${signature}`, {
		path: '/',
		httpOnly: true,
		secure: !dev,
		sameSite: 'lax',
		maxAge: SSO_CACHE_SECONDS
	});
}

/** The photo address AACCUP passes around: a short link, never the image itself. */
export const AVATAR_PATH = '/admin/me/avatar';

/**
 * Accounts stores uploaded photos as data URLs (up to a few MB of text). Copying that into the
 * cache cookie makes the browser drop the cookie, and into page data makes every admin page heavy.
 * So a data URL becomes AVATAR_PATH, which serves the image; a plain https link is kept.
 */
function displayImage(image: string | null | undefined): string | null {
	if (!image) return null;
	if (image.startsWith('data:image/')) return AVATAR_PATH;
	return /^https:\/\//.test(image) && image.length < 2000 ? image : null;
}

/** The user's photo as Accounts stores it, for AVATAR_PATH: a data URL or a link. */
export async function fetchSsoImage(request: Request): Promise<string | null> {
	const cookie = ctuCookies(request.headers.get('cookie'));
	if (!cookie) return null;
	return (await fetchSession(cookie))?.image ?? null;
}

async function fetchSession(cookie: string) {
	try {
		const response = await fetch(`${accountsUrl()}/api/auth/get-session`, {
			headers: { cookie, accept: 'application/json' },
			signal: AbortSignal.timeout(5000)
		});
		if (!response.ok) return null;

		const body = await response.json() as 
			{ 
				user?: { 
					id?: string;
					email?: string;
					name?: string;
					image?: string | null;
					banned?: boolean
				 }
			 } |
			null;

		const user = body?.user;
		if (!user?.id || !user.email || user.banned) return null;
		return user as typeof user & { id: string; email: string };
	} catch {
		return null;
	}
}

async function fetchSsoUser(cookie: string): Promise<SsoUser | null> {
	const user = await fetchSession(cookie);
	if (!user) return null;
	return { id: user.id, email: user.email.toLowerCase(), name: user.name ?? user.email, image: displayImage(user.image) };
}

export async function getSsoUser(request: Request, cookies: Cookies): Promise<SsoUser | null> {
	// Local development cannot receive the .ctu-moalboal.online cookie on localhost.
	// `dev` is false in production builds, so this override never ships.
	if (dev && AACCUP_DEV_SSO_EMAIL) {
		const email = AACCUP_DEV_SSO_EMAIL.toLowerCase();
		return { id: `dev:${email}`, email, name: email, image: null };
	}

	const cookie = ctuCookies(request.headers.get('cookie'));
	const fingerprint = cookie ? await sessionFingerprint(cookie) : null;
	if (!cookie || !fingerprint) {
		if (cookies.get(SSO_CACHE_COOKIE)) cookies.delete(SSO_CACHE_COOKIE, { path: '/' });
		return null;
	}

	const cached = await readSsoCache(cookies, fingerprint);
	if (cached) return cached;

	const user = await fetchSsoUser(cookie);
	if (user) await writeSsoCache(cookies, user, fingerprint);
	else if (cookies.get(SSO_CACHE_COOKIE)) cookies.delete(SSO_CACHE_COOKIE, { path: '/' });
	return user;
}

let serviceClient: SupabaseClient | null = null;

/** Server-only client. Used for the profile lookup and user provisioning, never sent to the browser. */
export function supabaseService(): SupabaseClient | null {
	if (!PUBLIC_SUPABASE_URL || !SUPABASE_SERVICE_ROLE_KEY) return null;

	serviceClient ??= createClient(PUBLIC_SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, { auth: { persistSession: false, autoRefreshToken: false } });

	return serviceClient;
}

export function supabaseAnon(): SupabaseClient | null {
	if (!PUBLIC_SUPABASE_URL || !PUBLIC_SUPABASE_ANON_KEY) return null;

	return createClient(PUBLIC_SUPABASE_URL, PUBLIC_SUPABASE_ANON_KEY, { auth: { persistSession: false, autoRefreshToken: false } });
}

export async function findStaffProfile(email: string): Promise<StaffProfile | null> {
	const service = supabaseService();
	if (!service) return null;

	const { data } = await service.from('profiles').select('id, email, full_name, role, program_id, area_id').// Exact match on the lowercased email. Never ilike: `_` and `%` would act as wildcards.
	eq('email', email.toLowerCase()).maybeSingle();

	if (!data || !STAFF_ROLES.includes(data.role)) return null;

	// Only task force members have area assignments; nobody else pays for the extra query.
	let areas: StaffProfile['areas'] = [];
	if (data.role === 'task_force') {
		const { data: rows } = await service.from('area_members').select('areas(id, program_id)').eq('profile_id', data.id);
		areas = (rows ?? []).flatMap((row) => (row.areas ? [row.areas as unknown as { id: string; program_id: string }] : []));
	}
	return { ...(data as Omit<StaffProfile, 'areas'>), areas };
}

/**
 * Staff sessions are real Supabase Auth sessions, so tokens are signed by the project's own
 * keys (currently ES256) and survive key rotation. After the SSO check, the server asks
 * Supabase for a one-time login link for the staff email (generateLink sends no email) and
 * redeems it immediately. Only the access token is kept, in an httpOnly cookie that lasts no
 * longer than the token. The refresh token is dropped: when the token expires or the person's
 * role changes, a new session is issued the same way, after the SSO and profile checks.
 */

const SESSION_COOKIE = 'aaccup_staff_session';

/** Cookies from before this change also hold a refresh_token; it is ignored and never written again. */
type StoredSession = { email: string; access_token: string; expires_at: number };

type Cookies = {
	get(name: string): string | undefined;
	set(name: string, value: string, options: { path: string; httpOnly?: boolean; secure?: boolean; sameSite?: 'lax'; maxAge?: number }): void;
	delete(name: string, options: { path: string }): void;
};

function claims(token: string): { app_metadata?: Record<string, unknown> } {
	try {
		return JSON.parse(atob(token.split('.')[1].replace(/-/g, '+').replace(/_/g, '/')));
	} catch {
		return {};
	}
}

/** The token's role/program/area must match the profile; otherwise a new session picks up the changes. */
function claimsMatch(token: string, profile: StaffProfile): boolean {
	const meta = claims(token).app_metadata ?? {};

	return meta.role === profile.role && (meta.program_id ?? null) === profile.program_id && (meta.area_id ?? null) === profile.area_id;
}

function readSession(cookies: Cookies): StoredSession | null {
	try {
		const raw = cookies.get(SESSION_COOKIE);
		return raw ? JSON.parse(raw) as StoredSession : null;
	} catch {
		return null;
	}
}

function saveSession(cookies: Cookies, email: string, session: { access_token: string; expires_at?: number }) {
	const now = Math.floor(Date.now() / 1000);
	const expires_at = session.expires_at ?? now + 3600;
	cookies.set(
		SESSION_COOKIE,
		JSON.stringify({
			email,
			access_token: session.access_token,
			expires_at
		} satisfies StoredSession),
		{ path: '/', httpOnly: true, secure: !dev, sameSite: 'lax', maxAge: Math.max(0, expires_at - now) }
	);
}

export function clearStaffSession(cookies: Cookies) {
	if (cookies.get(SESSION_COOKIE)) cookies.delete(SESSION_COOKIE, { path: '/' });
}

/**
 * Sign-out: revokes the Supabase session and drops both AACCUP cookies. Needs only the cookie, so
 * it also works for someone no longer on the list. Revoking is best effort and time-limited:
 * a Supabase problem must never keep a person signed in here.
 */
export async function endStaffSession(cookies: Cookies) {
	const token = readSession(cookies)?.access_token;
	const service = supabaseService();
	if (token && service) {
		try {
			const timeout = new Promise<never>((_, reject) => setTimeout(() => reject(new Error('timed out')), 5000));
			const { error } = await Promise.race([service.auth.admin.signOut(token, 'local'), timeout]);
			if (error) throw error;
		} catch (err) {
			console.error('AACCUP sign-out: could not revoke the session', err instanceof Error ? err.message : err);
		}
	}
	cookies.delete(SESSION_COOKIE, { path: '/' });
	cookies.delete(SSO_CACHE_COOKIE, { path: '/' });
}

function clientWithToken(token: string): SupabaseClient {
	return createClient(PUBLIC_SUPABASE_URL!, PUBLIC_SUPABASE_ANON_KEY!, {
		auth: { persistSession: false, autoRefreshToken: false },
		global: { headers: { Authorization: `Bearer ${token}` } }
	});
}

type IssuedSession = { access_token: string; expires_at?: number };

async function issueSession(email: string): Promise<IssuedSession | null> {
	const anon = supabaseAnon();
	const service = supabaseService();
	if (!anon || !service) return null;

	const { data: link, error: linkError } = await service.auth.admin.generateLink({ type: 'magiclink', email });
	if (linkError || !link.properties?.hashed_token) {
		console.error('AACCUP staff session: generateLink failed', linkError?.message);
		return null;
	}

	const { data, error } = await anon.auth.verifyOtp({ type: 'email', token_hash: link.properties.hashed_token });
	if (error || !data.session) {
		console.error('AACCUP staff session: verifyOtp failed', error?.message);
		return null;
	}
	return data.session;
}

/**
 * One page load sends several requests at once, and a new login link cancels the previous one.
 * When the token expires, requests for the same person share one new session instead of racing.
 */
const issuing = new Map<string, Promise<IssuedSession | null>>();

function issueSessionOnce(email: string): Promise<IssuedSession | null> {
	let pending = issuing.get(email);
	if (!pending) {
		// Another server instance may have issued a link in between, which cancels ours: try once more.
		pending = issueSession(email)
			.then((session) => session ?? issueSession(email))
			.finally(() => issuing.delete(email));
		issuing.set(email, pending);
	}
	return pending;
}

/** A Supabase client that acts as this staff member under RLS, or null when it cannot sign in. */
export async function supabaseAsStaff(profile: StaffProfile, cookies: Cookies): Promise<SupabaseClient | null> {
	if (!PUBLIC_SUPABASE_URL || !PUBLIC_SUPABASE_ANON_KEY) return null;

	const stored = readSession(cookies);
	const now = Math.floor(Date.now() / 1000);

	if (stored?.email === profile.email && stored.expires_at - 60 > now && claimsMatch(stored.access_token, profile)) {
		return clientWithToken(stored.access_token);
	}

	// No session, expired, or the role changed: issue a new one for the invited email.
	const session = await issueSessionOnce(profile.email);
	if (!session) return null;

	// The token is what RLS trusts. If it disagrees with the profile (a role edited outside
	// the People page), nobody is signed in rather than acting with the profile's role.
	if (!claimsMatch(session.access_token, profile)) {
		console.error('AACCUP staff session: token claims do not match the profile', profile.id);
		return null;
	}

	saveSession(cookies, profile.email, session);
	return clientWithToken(session.access_token);
}
