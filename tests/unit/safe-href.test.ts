import assert from 'node:assert/strict';
import { test } from 'node:test';
import { safeHref } from '../../src/lib/safe-href.ts';

const kept = [
	'https://ctu.example/a?b=1#c',
	'http://ctu.example',
	'HTTPS://ctu.example',
	'mailto:desk@ctu.example',
	'tel:+63321234567',
	'TEL:123',
	'/',
	'/bsie/documents?tab=1#top',
	'/%2f/evil.example',
	'/%09/evil.example'
];
for (const href of kept) {
	test(`keeps ${JSON.stringify(href)}`, () => assert.equal(safeHref(href), href));
}

const refused = [
	null,
	undefined,
	'',
	'   ',
	'#',
	'www.ctu.example',
	'//evil.example',
	'/\\evil.example',
	'\\\\evil.example',
	'/\t/evil.example',
	'/\n/evil.example',
	'/\r\n/evil.example',
	'/\t\\evil.example',
	'\t//evil.example',
	'/\u0000/evil.example',
	'javascript:alert(1)',
	'JavaScript:alert(1)',
	' javascript:alert(1)',
	'java\tscript:alert(1)',
	'java\nscript:alert(1)',
	'\u0001javascript:alert(1)',
	'javascript:alert(1)//https://ctu.example',
	'data:text/html,x',
	'da\tta:text/html,x',
	'vbscript:x',
	'file:///etc/hosts',
	'https:evil.example'
];
for (const href of refused) {
	test(`refuses ${JSON.stringify(href)}`, () => assert.equal(safeHref(href), '#'));
}

test('removes spaces around a link and control characters inside it', () => {
	assert.equal(safeHref('  https://ctu.example/a\n'), 'https://ctu.example/a');
	assert.equal(safeHref('https://ctu.\r\nexample/\ta'), 'https://ctu.example/a');
	assert.equal(safeHref('/bs\tie'), '/bsie');
});

test('a site path stays on this site in the browser, also with dot segments', () => {
	for (const href of ['/.//evil.example', '/x/..//evil.example', '/%2f/evil.example']) {
		assert.equal(new URL(safeHref(href), 'https://aaccup.example').origin, 'https://aaccup.example');
	}
});
