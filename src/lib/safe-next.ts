/**
 * Where to go after signing in. `next` comes from the address bar, so only a path on this site is
 * accepted; anything else becomes the fallback. The URL parser decides, not a pattern: like the
 * browser, it drops tabs and newlines and reads "\" as "/", so a disguised address on another
 * host shows its real origin.
 */
export function safeNext(next: string | null | undefined, origin: string, fallback = '/admin'): string {
	if (!next?.startsWith('/')) return fallback;
	try {
		const url = new URL(next, origin);
		// "/.//host" stays on this origin but resolves to the path "//host", which is another host
		// once it is used as an address by itself.
		if (url.origin !== new URL(origin).origin || url.pathname.startsWith('//')) return fallback;
		return url.pathname + url.search + url.hash;
	} catch {
		return fallback;
	}
}
