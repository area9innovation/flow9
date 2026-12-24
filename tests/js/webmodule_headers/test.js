// Run from the repository root: mise exec -- node --test tests/js/webmodule_headers/test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const { ServerResponse } = require('node:http');
const os = require('node:os');
const path = require('node:path');

test('addHttpHeader passes complete fields to the web module response', t => {
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'flow-webmodule-headers-'));
	t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
	fs.copyFileSync(path.join(__dirname, 'headers.flow'), path.join(dir, 'headers.flow'));
	const compiler = path.resolve(__dirname, '../../../bin/flowc1');
	execFileSync(compiler, ['headers.flow', 'server=0', 'nodejs=1', 'webmodule=1', 'es6=headers.js', 'obj=obj'], { cwd: dir, stdio: 'inherit' });

	const handle = require(path.join(dir, 'headers.js'));
	const response = new ServerResponse({ method: 'GET' });
	const fields = [];
	response.set = (name, value) => {
		fields.push([name, value]);
		response.setHeader(name, value);
	};
	handle({ method: 'GET', query: {} }, response);
	assert.deepEqual(fields, [
		['X-Compact', 'value'],
		['X-Note', 'first: second  \t third'],
		['X-Empty', ''],
		['X-Whitespace', ''],
	]);
});
