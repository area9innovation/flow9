// With Haxe, Playwright and Chrome available: node --test tests/js/file_auto_text.test.js
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { chromium } = require('playwright');

async function decode(page, bytes, legacy = false) {
	return page.evaluate(async ({ bytes, legacy }) => {
		const Reader = window.FileReader;
		const decoder = window.TextDecoder;
		const data = [], errors = [], events = [], completions = [];
		function recordRead(reader, method) {
			events.push(method);
			completions.push(new Promise(resolve => reader.addEventListener('loadend', resolve, { once: true })));
		}
		window.FileReader = class extends Reader {
			constructor() {
				super();
				this.addEventListener('load', () => events.push('load'));
			}
			readAsText(blob, encoding) { recordRead(this, encoding); super.readAsText(blob, encoding); }
			readAsArrayBuffer(blob) { recordRead(this, 'bytes'); super.readAsArrayBuffer(blob); }
		};
		if (legacy) window.TextDecoder = undefined;
		try {
			const file = new File([new Uint8Array(bytes)], 'sample.txt');
			FlowFileSystem.readFileEnc(file, 'text', 'auto', text => data.push(text), error => errors.push(error));
			// A fallback read, if any, is added during the first reader's load event.
			for (const completion of completions) await completion;
			return { data, errors, events };
		} finally {
			window.FileReader = Reader;
			window.TextDecoder = decoder;
		}
	}, { bytes, legacy });
}

test('browser automatic text decoding', async t => {
	const root = path.resolve(__dirname, '../..');
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'flow-auto-text-'));
	t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
	const runtime = path.join(dir, 'runtime.js');
	execFileSync('haxe', ['FlowFileSystem', '-cp', 'platforms/js', '-cp', 'platforms/common/haxe',
		'-D', 'jsruntime', '-D', 'js-classic', '-D', 'no-deprecation-warnings', '-js', runtime], { cwd: root });
	const browser = await chromium.launch({ channel: 'chrome' });
	t.after(() => browser.close());
	const page = await browser.newPage();
	await page.addScriptTag({ path: runtime });
	await t.test('valid UTF-8 containing U+FFFD round-trips in one read', async () => {
		const literal = 'x\uFFFDy';
		assert.deepEqual(await decode(page, [...Buffer.from(literal, 'utf8')]), {
			data: [literal], errors: [], events: ['bytes', 'load']
		});
	});
	await t.test('invalid UTF-8 falls back to Windows-1252 in one read', async () => {
		assert.deepEqual(await decode(page, [0x80]), { data: ['€'], errors: [], events: ['bytes', 'load'] });
	});
	await t.test('without TextDecoder the fallback starts after UTF-8 has loaded', async () => {
		assert.deepEqual(await decode(page, [0x80], true), {
			data: ['€'], errors: [], events: ['UTF8', 'load', 'CP1252', 'load']
		});
	});
});
