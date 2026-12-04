// With the startup scripts from #1835, compile host_bundle.flow with html=host.html html-predefined-params=name=bundle.
// With Playwright and Chrome available: BUNDLE_HTML=/path/to/host.html node --test host_bundle.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { chromium } = require('playwright');

test('bundle startup, cached, direct and bulk readers agree on host fields', async t => {
	const html = fs.readFileSync(process.env.BUNDLE_HTML);
	const browser = await chromium.launch({ channel: 'chrome' });
	t.after(() => browser.close());
	for (const [source, type, query, expected] of [
		['lang=en&name=embedded', 'params', '', 'embedded'],
		['ui:theme=dark&name=embedded', 'string', '', 'embedded'],
		['ui:theme=dark&name=embedded', 'url', '', 'bundle'],
		['https://example.invalid/books&name&more', 'string', '', 'bundle'],
		['https://example.invalid/books&name&more?name=from-url', 'url', '', 'from-url'],
		['ui:theme=dark&name=embedded', 'string', '?name=page', 'page'],
		['lang=en&name=embedded', 'params', '?name=', ''],
	]) {
		const page = await browser.newPage();
		try {
			await page.route('**/*', route => new URL(route.request().url()).pathname === '/book.html'
				? route.fulfill({contentType: 'text/html', body: html}) : route.abort());
			await page.addInitScript(({source, type}) => {
				if (type === 'url') window.urlParameters = new URL(source);
				else if (type === 'params') window.urlParameters = new URLSearchParams(source);
				else window.urlParameters = source;
				window.recordFlowParameters = (cached, direct, bulk) => {
					window.receivedNames = [window.scriptName, cached, direct, bulk];
				};
			}, {source, type});
			await page.goto('https://example.invalid/book.html' + query);
			await page.waitForFunction(() => Array.isArray(window.receivedNames));
			assert.deepEqual(await page.evaluate(() => window.receivedNames), Array(4).fill(expected), `${type}: ${source} ${query}`);
		} finally {
			await page.close();
		}
	}
});
