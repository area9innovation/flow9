// With the startup scripts from #1835, compile host_bundle.flow with html=host.html html-predefined-params=name=bundle,ui:theme=default.
// With Playwright and Chrome available: BUNDLE_HTML=/path/to/host.html node --test host_bundle.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { chromium } = require('playwright');

test('bundle startup, cached, direct and bulk readers agree on host fields', async t => {
	const html = fs.readFileSync(process.env.BUNDLE_HTML);
	const browser = await chromium.launch({ channel: 'chrome' });
	t.after(() => browser.close());
	for (const [source, type, query, name, theme = 'default', reading = ''] of [
		['lang=en&name=embedded', 'params', '', 'embedded'],
		['ui:theme=dark&name=embedded', 'string', '', 'embedded', 'dark'],
		['ui:theme=dark&name=embedded', 'url', '', 'bundle'],
		['https://example.invalid/books&name&more', 'string', '', 'bundle'],
		['https://example.invalid/books&name&more?name=from-url', 'url', '', 'from-url'],
		['ui:theme=dark&name=embedded', 'string', '?name=page', 'page', 'dark'],
		['lang=en&name=embedded', 'params', '?name=', ''],
		['ui:theme', 'string', '', 'bundle', ''],
		['ui:theme=', 'string', '', 'bundle', ''],
		['ui:theme&lang=en', 'string', '', 'bundle', ''],
		['ui:theme', 'url', '', 'bundle'],
		['ui:theme', 'string', '?ui:theme=page', 'bundle', 'page'],
		['ui:theme=night?preview&name=book', 'string', '', 'book', 'night?preview'],
		['mailto:reading=group@example.invalid?name=book', 'string', '', 'bundle', 'default', 'group@example.invalid?name=book'],
		['mailto:reading=group@example.invalid?name=book', 'url', '', 'book'],
		['mailto:reader@example.invalid?name=book', 'string', '', 'book'],
	]) {
		const page = await browser.newPage();
		try {
			await page.route('**/*', route => new URL(route.request().url()).pathname === '/book.html'
				? route.fulfill({contentType: 'text/html', body: html}) : route.abort());
			await page.addInitScript(({source, type}) => {
				if (type === 'url') window.urlParameters = new URL(source);
				else if (type === 'params') window.urlParameters = new URLSearchParams(source);
				else window.urlParameters = source;
				window.recordFlowParameters = reads => {
					window.received = Object.fromEntries(reads.map(([key, cached, direct, bulk]) => {
						const startup = getUrlParameter(key, window.location.href, window.urlParameters);
						return [key, [startup, cached, direct, bulk]];
					}));
				};
			}, {source, type});
			await page.goto('https://example.invalid/book.html' + query);
			await page.waitForFunction(() => !!window.received);
			assert.equal(await page.evaluate(() => window.scriptName), name);
			assert.deepEqual(await page.evaluate(() => window.received), {
				name: Array(4).fill(name), 'ui:theme': Array(4).fill(theme), 'mailto:reading': Array(4).fill(reading),
			}, `${type}: ${source} ${query}`);
		} finally {
			await page.close();
		}
	}
});
