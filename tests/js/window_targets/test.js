// Compile targets.flow with js=targets.js jslibrary=openUrl,openChecked,openAutoclose jslibraryobject=flowTargets.
// With Playwright and Chrome available, run: TARGETS_JS=/path/to/targets.js node --test test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const { chromium } = require('playwright');

test('fresh tabs have no opener and similarly spelled named tabs retain theirs', async t => {
	const browser = await chromium.launch({ channel: 'chrome' });
	t.after(() => browser.close());
	const context = await browser.newContext();
	const page = await context.newPage();
	await page.addScriptTag({ path: process.env.TARGETS_JS });
	for (const method of ['openUrl', 'openChecked', 'openAutoclose']) {
		for (const target of ['', '_bLaNk', '_blan\u212a']) {
			const opened = context.waitForEvent('page');
			await page.evaluate(([method, target]) => flowTargets[method](target), [method, target]);
			const child = await opened;
			const named = target === '_blan\u212a';
			assert.equal(await child.evaluate(() => window.opener !== null), named);
			if (named) {
				assert.equal(await child.evaluate(() => window.name), target);
				// A named child can communicate back and is reused on a later open.
				await child.evaluate(() => { window.opener.replyFrom = window; });
				assert.equal(await page.evaluate(name => window.open('', name) === window.replyFrom, target), true);
			}
			await child.close();
		}
	}
});
