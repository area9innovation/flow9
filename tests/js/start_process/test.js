// Run from the repository root: mise exec -- node --test tests/js/start_process/test.js
const { before, after, test } = require('node:test');
const assert = require('node:assert/strict');
const childProcess = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'flow-start-process-'));
let launch;
before(() => {
	fs.copyFileSync(path.join(__dirname, 'launcher.flow'), path.join(dir, 'launcher.flow'));
	const jar = path.resolve(__dirname, '../../../tools/flowc/flowc.jar');
	childProcess.execFileSync('java', ['-Xss32m', '-jar', jar, 'launcher.flow', 'server=0', 'obj=obj',
		'nodejs=1', 'es6=launcher.js', 'jslibrary=launch'], { cwd: dir, stdio: 'inherit' });
	launch = require(path.join(dir, 'launcher.js')).launch;
});
after(() => fs.rmSync(dir, { recursive: true, force: true }));

function run(command, args, input) {
	return new Promise(resolve => launch(command, args, dir, input, (code, stdout, stderr) => resolve({code, stdout, stderr})));
}

test('argv stays separate and the child gets stdin, EOF and its working directory', async () => {
	const script = `let input = ''; process.stdin.setEncoding('utf8');
		process.stdin.on('data', part => input += part);
		process.stdin.on('end', () => process.stdout.write(JSON.stringify([process.cwd(), process.argv.slice(1), input])));
		process.stderr.write('note');`;
	const args = ['', 'two words', 'café'];
	const {code, stdout, stderr} = await run(process.execPath, ['-e', script, ...args], 'one\ntwo');
	assert.equal(code, 0);
	assert.deepEqual(JSON.parse(stdout), [fs.realpathSync(dir), args, 'one\ntwo']);
	assert.equal(stderr, 'note');
	assert.equal((await run(process.execPath, ['-e', 'process.exitCode=7'], '')).code, 7);
	assert.equal((await run(path.join(dir, 'missing-executable'), [], '')).code, -200);
});

test('failed spawn without a pipe, a Windows DWORD, and a signal each complete once', async t => {
	for (const [error, expected] of [[{code: 'ENOENT'}, -200], [{code: 0xffffffff}, -1], [{signal: 'SIGTERM'}, -100]]) {
		const stub = t.mock.method(childProcess, 'execFile', (_command, _args, _options, cb) => {
			process.nextTick(() => cb(error, '', ''));
			return {stdin: null};
		});
		const results = [];
		launch('fixture', [], dir, 'input', (code, stdout, stderr) => results.push([code, stdout, stderr]));
		await new Promise(resolve => setImmediate(resolve));
		assert.deepEqual(results, [[expected, '', '']]);
		stub.mock.restore();
	}
});
