// With the JS parameter reader from #1845, compile field_names.flow with html=fields.html html-predefined-params=ui:theme=default.
// With Playwright and Chrome available: BUNDLE_HTML=/path/to/fields.html node --test field_names.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { chromium } = require('playwright');

test('startup and Flow look up decoded names in generated HTML', async t => {
	const html = fs.readFileSync(process.env.BUNDLE_HTML);
	const browser = await chromium.launch({ channel: 'chrome' });
	t.after(() => browser.close());
	for (const [type, theme, pageQuery, startupValue, flowValue] of [
		['params', 'dark', '', 'dark', 'dark'],
		['params', null, '', 'default', 'default'],
		['params', '', '', '', ''],
		['params', 'A+B C', '', 'A%2BB+C', 'A+B C'],
		['string', 'dark', '', 'dark', 'dark'],
		['url', 'dark', '', 'dark', 'dark'],
		['params', 'dark', '?ui%3Atheme=', '', ''],
		['params', 'dark', '?ui%3Atheme=A%2BB+C&ui:theme=last', 'A%2BB+C', 'last'],
	]) {
		const page = await browser.newPage();
		try {
			await page.route('**/*', route => new URL(route.request().url()).pathname === '/book.html'
				? route.fulfill({contentType: 'text/html', body: html}) : route.abort());
			await page.addInitScript(({type, theme}) => {
				const params = new URLSearchParams();
				if (theme !== null) params.append('ui:theme', theme);
				params.append('café+名', 'plus');
				params.append('café 名', 'space');
				params.append('ui%3Atheme', 'literal');
				if (type === 'url') window.urlParameters = new URL('https://example.invalid/host?' + params);
				else if (type === 'string') window.urlParameters = params.toString();
				else window.urlParameters = params;
				window.recordFieldNames = reads => {
					window.received = Object.fromEntries(reads.map(([key, cached, direct, bulk]) => {
						const startup = getUrlParameter(key, location.href, window.urlParameters);
						return [key, [startup, cached, direct, bulk]];
					}));
				};
			}, {type, theme});
			await page.goto('https://example.invalid/book.html' + pageQuery);
			await page.waitForFunction(() => !!window.received);
			assert.deepEqual(await page.evaluate(() => window.received), {
				'ui:theme': [startupValue, flowValue, flowValue, flowValue],
				'café+名': Array(4).fill('plus'), 'café 名': Array(4).fill('space'), 'ui%3Atheme': Array(4).fill('literal'),
			}, `${type}: ${theme} ${pageQuery}`);
		} finally {
			await page.close();
		}
	}
});
