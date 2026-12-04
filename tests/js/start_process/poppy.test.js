// Compile lib/tools/poppy/poppy.flow with nodejs=1 es6=poppy.js, then run:
// POPPY_JS=/path/to/poppy.js node --test tests/js/start_process/poppy.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path').win32;
const vm = require('node:vm');

test('Poppy compile uses the Windows distribution runner and literal arguments', () => {
	const bin = 'C:\\Flow Install\\bin';
	const exe = path.resolve(bin, '../platforms/qt/bin/windows/QtByteRunner.exe');
	const files = new Set([path.join(bin, 'flowcpp.bat'), exe]);
	const calls = [];
	const host = {
		process: {platform: 'win32', env: {PATH: `C:\\Other;"${bin}"`},
			argv: ['node', 'poppy.js', 'compile=1', 'code=nop', 'file=sample file.poppy'],
			stdout: {write() {}}, exit() {}},
		console,
		require(name) {
			if (name === 'fs') return {...fs, existsSync: file => files.has(file), writeFileSync() {}};
			if (name === 'path') return path;
			if (name === 'child_process') return {execFile(command, args, options, done) {
				calls.push([command, [...args], options.cwd]);
				done(null, '', '');
				return {stdin: null};
			}};
			return require(name);
		},
	};
	host.global = host;
	vm.runInNewContext(fs.readFileSync(process.env.POPPY_JS, 'utf8'), host);
	assert.deepEqual(calls, [[exe, ['--min-heap', '1024', '--max-heap', '1024', 'sample file.flow'], '.']]);
});
