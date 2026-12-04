// With Haxe, Playwright and Chrome available: node --test tests/js/file_url.test.js
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { chromium } = require('playwright');

async function loadFile(page, url) {
	return page.evaluate(async url => {
		const files = [];
		const errors = [];
		// Observe the actual request's terminal event, even if the native omits a callback.
		const OriginalXHR = window.XMLHttpRequest;
		let request;
		window.XMLHttpRequest = class extends OriginalXHR {
			constructor() { super(); request = this; }
		};
		try {
			FlowFileSystem.makeFileByBlobUrl(url, 'clip.mp4', file => files.push(file), error => errors.push(error));
		} finally {
			window.XMLHttpRequest = OriginalXHR;
		}
		await new Promise(resolve => request.addEventListener('loadend', resolve, { once: true }));
		return {
			files: await Promise.all(files.map(async file => ({ name: file.name, bytes: [...new Uint8Array(await file.arrayBuffer())] }))),
			errors
		};
	}, url);
}

test('browser URL-to-file callbacks', async t => {
	const root = path.resolve(__dirname, '../..');
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'flow-file-url-'));
	t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
	const runtime = path.join(dir, 'runtime.js');
	execFileSync('haxe', ['FlowFileSystem', '-cp', 'platforms/js', '-cp', 'platforms/common/haxe',
		'-D', 'jsruntime', '-D', 'js-classic', '-D', 'no-deprecation-warnings', '-js', runtime], { cwd: root });
	const browser = await chromium.launch({ channel: 'chrome' });
	t.after(() => browser.close());
	const page = await browser.newPage();
	const bytes = [0, 10, 255];
	await page.route('**/*', route => {
		switch (new URL(route.request().url()).pathname) {
			case '/': return route.fulfill({ contentType: 'text/html', body: '<title>File test</title>' });
			case '/movie.mp4': return route.fulfill({ body: Buffer.from(bytes) });
			case '/missing.mp4': return route.fulfill({ status: 404, body: '' });
			case '/interrupted.mp4': return route.abort('connectionreset');
			default: return route.abort();
		}
	});
	await page.goto('https://files.invalid/');
	await page.addScriptTag({ path: runtime });
	await t.test('a relative URL delivers one named file with its bytes', async () => {
		assert.deepEqual(await loadFile(page, 'movie.mp4'), { files: [{ name: 'clip.mp4', bytes }], errors: [] });
	});
	for (const url of ['missing.mp4', 'interrupted.mp4']) {
		await t.test(`${url} delivers one error and no file`, async () => {
			const result = await loadFile(page, url);
			assert.deepEqual(result.files, []);
			assert.equal(result.errors.length, 1);
			assert.equal(typeof result.errors[0], 'string');
		});
	}
});
