// Compile host_bundle.flow with html=host.html html-predefined-params=name=bundle,ui:theme=default.
// With Playwright and Chrome available: BUNDLE_HTML=/path/to/host.html node --test host_bundle.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');

test('cached, direct and bulk Flow reads use page, host, then bundle defaults', { skip: !process.env.BUNDLE_HTML }, async t => {
	const html = fs.readFileSync(process.env.BUNDLE_HTML);
	const browser = await require('playwright').chromium.launch({ channel: 'chrome' });
	t.after(() => browser.close());
	for (const [host, query, name, theme = 'default'] of [
		[undefined, '', 'bundle'],
		['?name=host', '', 'host'],
		['lang=en&name=host', '', 'host'],
		['name=embedded&ui:theme=dark', '', 'embedded', 'dark'],
		['?name=embedded', '?name=page', 'page'],
		['?name=embedded', '?name=', ''],
		['name=&ui:theme', '', '', ''],
		['ui:theme=night?preview&name=book', '', 'book', 'night?preview'],
	]) {
		const page = await browser.newPage();
		try {
			await page.route('**/*', route => new URL(route.request().url()).pathname === '/book.html'
				? route.fulfill({contentType: 'text/html', body: html}) : route.abort());
			await page.addInitScript(host => {
				window.urlParameters = host;
				window.recordFlowParameters = reads => { window.received = reads; };
			}, host);
			await page.goto('https://example.invalid/book.html' + query);
			await page.waitForFunction(() => !!window.received);
			assert.deepEqual(await page.evaluate(() => window.received), [
				['name', name, name, name], ['ui:theme', theme, theme, theme],
			], `${host} ${query}`);
		} finally {
			await page.close();
		}
	}
});
