// Run with: node --test tests/js/bundle_parameters/test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const startup = ['jsutils.js', 'jscommon.js'].map(file =>
	fs.readFileSync(path.resolve(__dirname, '../../../www/js', file), 'utf8')
).join('\n');

function load(query, hostQuery) {
	const context = {
		window: { location: { href: 'https://example.invalid/book.html' + query }, urlParameters: hostQuery },
		htmlBundle: true,
		predefinedBundleParams: [['name', 'bundle'], ['splashscreen', 'show'], ['splashscreen', 'none']],
		UAParser: class { getBrowser() { return {}; } getOS() { return {}; } getDevice() { return {}; } },
	};
	vm.runInNewContext(startup, context);
	return context;
}

test('startup selects the page name, then host name, then bundle default', () => {
	assert.equal(load('?name=page', '?name=embedded').scriptName, 'page');
	assert.equal(load('', '?name=embedded').scriptName, 'embedded');
	assert.equal(load('?name=', '?name=embedded').scriptName, '');
	assert.equal(load('?name=', '?other=1').scriptName, '');
	assert.equal(load('', '?name=').scriptName, '');
	assert.equal(load('', '?other=1').scriptName, 'bundle');
});

test('bare and empty fields override defaults; bootstrap returns the first raw value', () => {
	const read = query => load(query).getUrlParameter('splashscreen');
	assert.equal(read('?splashscreen'), '');
	assert.equal(read('?splashscreen=&other=1'), '');
	assert.equal(read('?splashscreen=a%20b+c=d&splashscreen=second'), 'a%20b+c=d');
	assert.equal(read('?splashscreenMode=show#?splashscreen'), 'none');
});

test('page and script paths never supply fields; a host can pass a URL or raw query', () => {
	const host = new URL('https://example.invalid/embedded.html?name=embedded');
	for (const input of [host, host.href, '?name=embedded', 'name=embedded',
		new URLSearchParams('lang=en&name=embedded'), 'ui:theme=dark&name=embedded']) {
		const app = load('/guides&name&extras/book.html', input);
		assert.equal(app.scriptName, 'embedded');
		assert.equal(typeof app.window.setLeaveWarningText, 'function');
		assert.equal(app.getUrlParameter('name', 'scripts&name&assets/flow.js'), 'bundle');
	}
	assert.equal(load('', 'https://example.invalid/guides&name&extras/book.html').scriptName, 'bundle');
	assert.equal(load('', new URL('ui:theme=dark&name=embedded')).scriptName, 'bundle');
	assert.equal(load('').getUrlParameter('name', new URLSearchParams('name=a%2Bb%20c&name=second')), 'a%2Bb+c');
	assert.equal(load('?name', new URLSearchParams('name=embedded')).scriptName, '');
	assert.equal(load('', 'name=guide?part&extra=one').scriptName, 'guide?part');
});

test('query names decode exactly once across serialized and structured sources', () => {
	const app = load('');
	app.predefinedBundleParams.push(['ui:theme', 'default']);
	const pairs = [['ui:theme', 'dark'], ['café+名', 'plus'], ['café 名', 'space'],
		['ui%3Atheme', 'literal'], ['part=a&b', 'delimiters']];
	const params = new URLSearchParams(pairs);
	const url = new URL('https://example.invalid/book?' + params);
	for (const source of [params, url, url.href, '?' + params]) {
		for (const [key, value] of pairs) assert.equal(app.getUrlParameter(key, source), value);
	}
	params.set('ui:theme', '');
	assert.equal(app.getUrlParameter('ui:theme', url.origin, params), '');
	assert.equal(app.getUrlParameter('ui:theme', '?ui%3Atheme=A%2BB+C=D&ui:theme=second'), 'A%2BB+C=D');
	assert.equal(app.getUrlParameter('bad%2G+key', '?bad%2G+key=present'), 'present');
});
