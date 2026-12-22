// Run with Node (native FormData/Blob), Haxe and hxnodejs: node --test test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const { execFileSync } = require('node:child_process');

test('NW.js sends all named files in order or reports the failed read without sending', async t => {
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'flow-attachments-'));
	t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
	const root = path.resolve(__dirname, '../../..');
	const outFile = path.join(dir, 'nw.js');
	execFileSync('haxe', ['-cp', __dirname, '-cp', 'platforms/js', '-cp', 'platforms/common/haxe',
		'-lib', 'hxnodejs', '-D', 'nwjs', '-D', 'jsruntime', '-D', 'no-deprecation-warnings',
		'-dce', 'full', '-main', 'AttachmentExports', '-js', outFile], { cwd: root, stdio: 'inherit' });
	const upload = require(outFile);
	const sends = [];
	global.XMLHttpRequest = class {
		open(method) { assert.equal(method, 'POST'); }
		send(form) { sends.push(form); this.status = 200; this.responseText = 'done'; this.onload(); }
	};
	t.after(() => { delete global.XMLHttpRequest; });
	const first = path.join(dir, 'sample.bin');
	const second = path.join(dir, 'empty.txt');
	const bytes = Buffer.from([0, 255, 10, 128]);
	fs.writeFileSync(first, bytes);
	fs.writeFileSync(second, '');
	function request(secondPath) {
		return new Promise((resolve, reject) => upload('/upload', [], [], [['part', first], ['part', secondPath]], resolve, reject));
	}
	assert.equal(await request(second), 'done');
	assert.equal(sends.length, 1);
	const parts = [...sends[0]];
	assert.deepEqual(parts.map(([field, file]) => [field, file.name]), [['part', 'sample.bin'], ['part', 'empty.txt']]);
	fs.writeFileSync(first, 'changed after send');
	assert.deepEqual(Buffer.from(await parts[0][1].arrayBuffer()), bytes);
	assert.equal(parts[1][1].size, 0);
	let errors = 0;
	await new Promise(resolve => upload('/upload', [], [], [['part', first], ['part', path.join(dir, 'missing')]],
		assert.fail, () => { errors++; resolve(); }));
	assert.equal(errors, 1);
	assert.equal(sends.length, 1);

	// A failure creating the second snapshot must also discard the partial form.
	const File = global.File;
	t.after(() => { global.File = File; });
	global.File = class extends File {
		constructor(parts, name) {
			if (name === 'empty.txt') throw new Error('snapshot failed');
			super(parts, name);
		}
	};
	await assert.rejects(request(second), err => err === 'Could not read attachment');
	assert.equal(sends.length, 1);
});
