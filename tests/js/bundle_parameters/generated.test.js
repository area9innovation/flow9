// Compile bundle.flow twice: with html=bundle.html html-predefined-params=name=bundle,splashscreen=none
// and with html=plain.html alone. With Playwright and Chrome available, run:
// BUNDLE_HTML=/path/to/bundle.html PLAIN_HTML=/path/to/plain.html node --test generated.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { chromium } = require('playwright');

test('the generated page completes startup with host query strings and browser URL objects', async t => {
	const browser = await chromium.launch({ channel: 'chrome' });
	t.after(() => browser.close());
	const path = '/guides&name&extras/book.html';
	async function check(html, query, source, type, name) {
		const context = await browser.newContext();
		try {
			await context.route('**/*', route => new URL(route.request().url()).pathname === path
				? route.fulfill({ contentType: 'text/html', body: html }) : route.abort());
			await context.addInitScript(({ source, type }) => {
				if (type === 'url') window.urlParameters = new URL(source);
				else if (type === 'params') window.urlParameters = new URLSearchParams(source);
				else window.urlParameters = source;
				window.bundleStarted = (name, splash) => { window.flowParameters = [name, splash]; };
			}, { source, type });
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
	for (const [file, fallback] of [[process.env.BUNDLE_HTML, 'bundle'], [process.env.PLAIN_HTML, '']]) {
		const html = fs.readFileSync(file);
		await check(html, '', 'https://example.invalid/host?name=embedded', 'string', 'embedded');
		await check(html, '', 'https://example.invalid/host?name=embedded', 'url', 'embedded');
		await check(html, '', 'https://example.invalid/path&name&extras', 'string', fallback);
		await check(html, '', 'lang=en&name=reader?preview&mode=book', 'string', 'reader?preview');
		await check(html, '', 'lang=en&name=embedded', 'params', 'embedded');
		await check(html, '', 'ui:theme=dark&name=embedded', 'string', 'embedded');
		await check(html, '', 'ui:theme=dark&name=embedded', 'url', fallback);
		await check(html, '?name=&splashscreen', 'lang=en&name=embedded', 'params', '');
	}
});
