// With Haxe, Playwright and Chrome available: node --test tests/js/file_picker.test.js
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { chromium } = require('playwright');

test('browser file picker types', async t => {
	const root = path.resolve(__dirname, '../..');
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'flow-file-picker-'));
	t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
	const runtime = path.join(dir, 'runtime.js');
	execFileSync('haxe', ['FlowFileSystem', '-cp', 'platforms/js', '-cp', 'platforms/common/haxe',
		'-D', 'jsruntime', '-D', 'js-classic', '-D', 'no-deprecation-warnings', '-js', runtime], { cwd: root });
	const browser = await chromium.launch({ channel: 'chrome' });
	t.after(() => browser.close());
	const page = await browser.newPage();
	await page.addScriptTag({ path: runtime });
	const files = [
		['compact.txt', 'text/plain;charset=utf-8'], ['spaced.txt', 'text/plain ; charset=utf-8'],
		['photo.JPG', 'image/jpeg'], ['unknown', '']
	].map(([name, mimeType]) => ({ name, mimeType, buffer: Buffer.from('sample') }));
	const all = files.map(file => file.name);
	const archives = ['notes.TAR.GZ', 'other.gz', 'notar.gz', '.JPG', 'jpg', 'noext'].map(name => ({
		name, mimeType: name === 'noext' ? 'image/png' : 'application/octet-stream', buffer: Buffer.from('sample')
	}));
	const cases = [
		[['text/plain'], 'text/plain', ['compact.txt', 'spaced.txt']],
		[['image/*'], 'image/*', ['photo.JPG']],
		[['', '.', '*.jpg'], '.jpg', ['photo.JPG']],
		[['', '.'], '', []],
		[['*.txt', '*.*'], '', all],
		[['jpg', 'text/*'], '.jpg,text/*', ['compact.txt', 'spaced.txt'], 2],
		[['jpg'], '.jpg', [], 2],
		[[' *.Tar.GZ ', 'jpg', 'image/*'], '.tar.gz,.jpg,image/*', ['notes.TAR.GZ', '.JPG', 'noext'], 10, archives],
		...['jpg', '.JPG', '*.Jpg'].map(type => [[type], '.jpg', ['photo.JPG']]),
		...[[], ['*'], ['*.*'], ['.*'], ['*.']].map(types => [types, '', all])
	];
	for (const [types, accept, expected, limit = 10, selection = files] of cases) {
		await t.test(`filter ${JSON.stringify(types)} limit ${limit}`, async () => {
			const chooserEvent = page.waitForEvent('filechooser');
			await page.evaluate(({types, limit}) => {
				window.selected = null;
				FlowFileSystem.openFileDialog(limit, types, files => { window.selected = files.map(file => file.name); });
			}, {types, limit});
			const chooser = await chooserEvent;
			assert.equal(await chooser.element().getAttribute('accept'), accept);
			await chooser.setFiles(selection);
			await page.waitForFunction(() => window.selected !== null);
			assert.deepEqual(await page.evaluate(() => window.selected), expected);
		});
	}
});
