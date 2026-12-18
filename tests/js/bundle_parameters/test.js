// Run with: node --test tests/js/bundle_parameters/test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const [jsutils, jscommon] = ['jsutils.js', 'jscommon.js'].map(file =>
	fs.readFileSync(path.resolve(__dirname, '../../../www/js', file), 'utf8')
);

function load(query, hostQuery, getHost, utils = jsutils) {
	const context = {
		URL,
		window: { location: { href: 'https://example.invalid/book.html' + query }, urlParameters: hostQuery },
		htmlBundle: true,
		predefinedBundleParams: [['name', 'bundle'], ['splashscreen', 'show'], ['splashscreen', 'none']],
		UAParser: class { getBrowser() { return {}; } getOS() { return {}; } getDevice() { return {}; } },
	};
	if (getHost) Object.defineProperty(context.window, 'urlParameters', {get: getHost});
	vm.runInNewContext(utils + '\n' + jscommon, context);
	return context;
}

test('jscommon starts with a project jsutils that only supplies getUrlParameter', () => {
	const utils = `function getUrlParameter(key, url) {
		return new URL(url || window.location.href).searchParams.get(key) || '';
	}`;
	const host = 'https://example.invalid/host?name=embedded';
	for (const [query, expected] of [['?name=reader', 'reader'], ['', 'embedded']]) {
		const app = load(query, host, null, utils);
		assert.equal(app.scriptName, expected);
		assert.equal(typeof app.window.setLeaveWarningText, 'function');
	}
});

test('startup selects the page name, then host name, then bundle default', () => {
	assert.equal(load('?name=page', '?name=embedded').scriptName, 'page');
	assert.equal(load('', '?name=embedded').scriptName, 'embedded');
	assert.equal(load('?name=', '?name=embedded').scriptName, '');
	assert.equal(load('?name=', '?other=1').scriptName, '');
	assert.equal(load('', '?name=').scriptName, '');
	assert.equal(load('', '?other=1').scriptName, 'bundle');
});

test('startup only asks the host for a missing name', () => {
	let reads = 0;
	const start = query => load(query, null, () => { reads++; return '?name=embedded'; }).scriptName;
	assert.equal(start('?name=page'), 'page');
	assert.equal(start('?na%6de&name=other'), '');
	assert.equal(start('?name='), '');
	assert.equal(reads, 0);
	assert.equal(start('?other=1'), 'embedded');
	assert.equal(reads, 1);
});

test('startup keys match exact decoded names and keep the first raw value on live inputs', () => {
	const app = load('');
	const host = new URLSearchParams('name=one');
	for (const key of ['name', 'slave', 'scormAPI', 'splashscreen']) {
		const encoded = [...key].map(c => '%' + c.charCodeAt(0).toString(16)).join('');
		app.window.location.href = `?${key}x=wrong&${encoded.toUpperCase()}=a+b%20=c&${key}=last`;
		assert.equal(app.getUrlParameter(key), 'a+b%20=c');
		assert.equal(app.getUrlParameter(key, `?${key}%2G=other&${encoded}&${key}=last`), '');
	}
	app.window.location.href = '?Name=other#?name=fragment';
	const read = () => app.getUrlParameter('name', null, host);
	assert.equal(read(), 'one');
	host.set('name', 'two');
	assert.equal(read(), 'two');
	host.delete('name');
	assert.equal(read(), 'bundle');
	app.predefinedBundleParams[0][1] = 'changed';
	assert.equal(read(), 'changed');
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
