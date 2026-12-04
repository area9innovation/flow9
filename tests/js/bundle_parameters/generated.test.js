// Compile bundle.flow with html=bundle.html html-predefined-params=name=bundle,splashscreen=none.
// With Playwright and Chrome available, run: BUNDLE_HTML=/path/to/bundle.html node --test generated.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { chromium } = require('playwright');

test('the generated page completes startup with host query strings and browser URL objects', async t => {
	const html = fs.readFileSync(process.env.BUNDLE_HTML);
	const browser = await chromium.launch({ channel: 'chrome' });
	t.after(() => browser.close());
	const path = '/guides&name&extras/book.html';
	for (const [query, source, asUrl, name] of [
		['', 'https://example.invalid/host?name=embedded', false, 'embedded'],
		['', 'https://example.invalid/host?name=embedded', true, 'embedded'],
		['', 'lang=en&name=reader?preview&mode=book', false, 'reader?preview'],
		['?name=&splashscreen', 'https://example.invalid/host?name=embedded', true, ''],
	]) {
		const context = await browser.newContext();
		try {
			await context.route('**/*', route => new URL(route.request().url()).pathname === path
				? route.fulfill({ contentType: 'text/html', body: html }) : route.abort());
			await context.addInitScript(({ source, asUrl }) => {
				window.urlParameters = asUrl ? new URL(source) : source;
				window.bundleStarted = (name, splash) => { window.flowParameters = [name, splash]; };
			}, { source, asUrl });
			const page = await context.newPage();
			const errors = [];
			page.on('pageerror', error => errors.push(error.message));
			await page.goto('https://example.invalid' + path + query);
			await page.waitForFunction(() => Array.isArray(window.flowParameters));
			assert.equal(await page.evaluate(() => window.scriptName), name);
			assert.equal(await page.evaluate(() => typeof window.setLeaveWarningText), 'function');
			if (query) {
				assert.deepEqual(await page.evaluate(() => window.flowParameters), ['', '']);
				assert.equal(await page.locator('#splash_container').count(), 1);
			}
			assert.deepEqual(errors, []);
		} finally {
			await context.close();
		}
	}
});
