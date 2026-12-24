// Run with: node --test tests/js/bundle_parameters/test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const url = 'https://example.invalid/book.html';
const cases = [ // page query, host query, expected script name
	['', undefined, 'app'],
	['?name=page', undefined, 'page'],
	['', '?name=host', 'host'],
	['?name=', undefined, ''],
	['?name=page', '?name=host', 'page'],
	['?name=', '?name=host', ''],
];

test('startup uses page, host and bundled names in that order', () => {
	const scripts = ['jsutils.js', 'jscommon.js'].map(file =>
		fs.readFileSync(path.resolve(__dirname, '../../../www/js', file), 'utf8')
	).join('\n');
	for (const [query, host, name] of cases) {
		const app = {
			window: { location: { href: url + query }, urlParameters: host },
			htmlBundle: true,
			predefinedBundleParams: [['name', 'app'], ['splashscreen', 'none']],
			UAParser: class { getBrowser() { return {}; } getOS() { return {}; } getDevice() { return {}; } },
		};
		vm.runInNewContext(scripts, app);
		assert.equal(app.scriptName, name);
		assert.equal(app.getUrlParameter('splashscreen'), 'none');
	}
});

// For Chrome with Playwright, compile bundle.flow with html=bundle.html
// html-predefined-params=name=app,splashscreen=none and run with BUNDLE_HTML=bundle.html.
test('generated HTML selects the script and suppresses the splash', { skip: !process.env.BUNDLE_HTML }, async t => {
	const html = fs.readFileSync(process.env.BUNDLE_HTML);
	const browser = await require('playwright').chromium.launch({ channel: 'chrome' });
	t.after(() => browser.close());
	for (const [query, host, name] of cases) {
		const page = await browser.newPage();
		const errors = [];
		page.on('pageerror', error => errors.push(error.message));
		await page.route('**/*', route => route.request().url() === url + query
			? route.fulfill({ contentType: 'text/html', body: html }) : route.abort());
		await page.addInitScript(host => {
			window.urlParameters = host;
			window.bundleStarted = (_, splash) => { window.flowSplash = splash; };
		}, host);
		await page.goto(url + query);
		await page.waitForFunction(() => window.flowSplash === 'none');
		assert.equal(await page.evaluate(() => window.scriptName), name);
		assert.equal(await page.locator('#splash_container').count(), 0);
		assert.deepEqual(errors, []);
		await page.close();
	}
});
