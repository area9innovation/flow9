// Run with Haxe on PATH: node --test tests/js/object_size.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');

test('evaluateObjectSize counts each distinct object once, with or without Set', t => {
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'flow-object-size-'));
	t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
	const output = path.join(dir, 'native.js');
	execFileSync('haxe', [
		'-cp', 'platforms/js', '-cp', 'platforms/common/haxe', '-D', 'jsruntime',
		'-D', 'js-classic', '-D', 'no-deprecation-warnings', 'Native', '-js', output,
	], { cwd: path.resolve(__dirname, '../..') });
	const runtime = new vm.Script(fs.readFileSync(output, 'utf8'));
	const shared = { x: 42 };
	const graph = [shared, shared, { x: 42 }];
	graph.push(graph);

	for (const set of [Set, undefined]) {
		const browser = {
			Set: set,
			navigator: { userAgent: '' },
			location: { href: '', search: '', hash: '' },
			matchMedia: () => ({ matches: false }),
		};
		browser.window = browser;
		runtime.runInNewContext(browser);
		// Two objects, each with a two-byte key and an eight-byte number.
		assert.equal(browser.Native.evaluateObjectSize(graph), 20, set ? 'with Set' : 'without Set');
	}
});
