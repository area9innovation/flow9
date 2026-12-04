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
