import assert from 'node:assert/strict';
import { test } from 'node:test';
import { safeNext } from '../../src/lib/safe-next.ts';

const ORIGIN = 'https://aaccup.example';

const kept = [
	'/',
	'/admin',
	'/admin/programs/1/documents/2?tab=files&q=a%20b#top',
	'/admin?next=https://evil.example',
	'/admin?next=//evil.example',
	// Encoded separators stay encoded, so they are only part of a path on this site.
	'/%2f/evil.example',
	'/%2F%2Fevil.example',
	'/%5cevil.example',
	'/%09/evil.example'
];
for (const next of kept) {
	test(`keeps ${JSON.stringify(next)}`, () => assert.equal(safeNext(next, ORIGIN), next));
}

const refused = [
	null,
	undefined,
	'',
	' ',
	'admin',
	'?a=1',
	'#top',
	' /admin',
	'\t/admin',
	'//evil.example',
	'///evil.example',
	'/\\evil.example',
	'\\\\evil.example',
	'\\/evil.example',
	'/\t/evil.example',
	'/\n/evil.example',
	'/\r\n/evil.example',
	'/\t\\evil.example',
	'/.//evil.example',
	'/./\\evil.example',
	'/x/..//evil.example',
	'/%2e//evil.example',
	'/\t.//evil.example',
	'//aaccup.example@evil.example',
	'//aaccup.example:444/admin',
	'//[',
	'https://evil.example',
	'https://aaccup.example/admin',
	'https:evil.example',
	'javascript:alert(1)',
	'java\nscript:alert(1)',
	'data:text/html,x'
];
for (const next of refused) {
	test(`refuses ${JSON.stringify(next)}`, () => assert.equal(safeNext(next, ORIGIN), '/admin'));
}

test('the result never leaves the site when resolved again', () => {
	for (const next of [...kept, ...refused]) {
		assert.equal(new URL(safeNext(next, ORIGIN), ORIGIN).origin, ORIGIN);
	}
});

test('a value decoded from the address bar is checked after decoding', () => {
	const next = new URL(`${ORIGIN}/admin/login?next=/%09/evil.example`).searchParams.get('next');
	assert.equal(safeNext(next, ORIGIN), '/admin');
});

test('normalizes dot segments and stray tabs', () => {
	assert.equal(safeNext('/admin/../admin/people', ORIGIN), '/admin/people');
	assert.equal(safeNext('/ad\tmin', ORIGIN), '/admin');
});

test('uses the given fallback, also for an invalid origin', () => {
	assert.equal(safeNext('//evil.example', ORIGIN, '/home'), '/home');
	assert.equal(safeNext('/admin/people', 'not an origin', '/home'), '/home');
});
