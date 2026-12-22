/**
 * Links typed by staff are stored as text, so a `javascript:` or `data:` link must never reach
 * an href. Allowed: http(s), mailto, tel, and a same-site path that starts with a single "/".
 * Anything else becomes "#". Control characters are removed first: browsers ignore tabs and
 * newlines inside a link, so the check must read the link the way the browser will.
 */
export function safeHref(href: string | null | undefined): string {
	const value = (href ?? '').replace(/[\u0000-\u001f\u007f-\u009f]/g, '').trim();
	if (/^(https?:\/\/|mailto:|tel:)/i.test(value)) return value;
	if (/^\/(?![/\\])/.test(value)) return value;
	return '#';
}
