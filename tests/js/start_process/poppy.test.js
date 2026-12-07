// Compile lib/tools/poppy/poppy.flow with nodejs=1 es6=poppy.js. For the NW.js host fixture use
// nwjs=1 es6=poppy.js jslibrary=main jslibraryobject=poppyFixture dce-remove-main=0. Then run:
// POPPY_JS=/path/to/poppy.js node --test tests/js/start_process/poppy.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path').win32;
const vm = require('node:vm');

const bin = 'C:\\Flow; Install\\bin';
const exe = path.resolve(bin, '../platforms/qt/bin/windows/QtByteRunner.exe');
const runnerCall = [exe, ['--min-heap', '1024', '--max-heap', '1024', 'sample file.flow'], '.'];
const directCall = ['flowcpp', ['sample file.flow'], '.'];

function compilePoppy(cwd, env, extraFiles = []) {
	const files = new Set([path.join(bin, 'flowcpp.bat'), exe, ...extraFiles]);
	const argv = ['compile=1', 'code=nop', 'file=sample file.poppy'];
	const calls = [];
	const host = {
		process: {platform: 'win32', cwd: () => cwd, env, argv: ['node', 'poppy.js', ...argv],
			stdout: {write() {}}, exit() {}},
		location: {href: 'file:///app.html', search: ''},
		localStorage: {getItem: () => null},
		poppyFixture: null,
		getOs: () => 'Windows,other', getUserAgent: () => '', getVersion: () => '',
		getBrowser: () => 'Chrome', getResolution: () => '', getDeviceType: () => 'desktop',
		console,
		require(name) {
			if (name === 'fs') return {...fs, statSync: file => ({isFile: () => files.has(path.resolve(cwd, file))}), writeFileSync() {}};
			if (name === 'path') return {...path, resolve: (...parts) => path.resolve(cwd, ...parts)};
			if (name === 'nw.gui') return {App: {argv}};
			if (name === 'child_process') return {execFile(command, args, options, done) {
				calls.push([command, [...args], options.cwd]);
				done(null, '', '');
				return {stdin: null};
			}};
			return require(name);
		},
	};
	host.global = host;
	host.window = host;
	vm.runInNewContext(fs.readFileSync(process.env.POPPY_JS, 'utf8'), host);
	if (host.poppyFixture) host.poppyFixture.main();
	return calls;
}

test('quoted and relative PATH entries locate the runner without splitting arguments', () => {
	for (const quote of ['"', "'"]) {
		assert.deepEqual(compilePoppy('C:\\Work', {PATH: `C:\\Other;${quote}${bin}${quote};C:\\Last`}), [runnerCall]);
	}
	assert.deepEqual(compilePoppy(path.dirname(bin), {PATH: 'bin'}), [runnerCall]);
});

test('cwd is searched first unless disabled; direct executables keep their precedence', () => {
	assert.deepEqual(compilePoppy(bin, {}), [runnerCall]);
	assert.deepEqual(compilePoppy(bin, {PATH: 'C:\\Other'}, ['C:\\Other\\flowcpp.exe']), [runnerCall]);
	assert.deepEqual(compilePoppy(bin, {PATH: 'C:\\Other', NoDefaultCurrentDirectoryInExePath: ''}), [directCall]);
	const env = {PATH: `C:\\Other;"${bin}"`};
	assert.deepEqual(compilePoppy('C:\\Work', env, ['C:\\Work\\flowcpp.exe']), [directCall]);
	assert.deepEqual(compilePoppy('C:\\Work', env, ['C:\\Other\\flowcpp.com']), [directCall]);
});

test('a drive-only entry searches the drive cwd, while a rooted entry searches its root', () => {
	const lookup = PATH => ({PATH, NoDefaultCurrentDirectoryInExePath: '1'});
	assert.deepEqual(compilePoppy(bin, lookup('C:')), [runnerCall]);
	assert.deepEqual(compilePoppy(bin, lookup('C:\\')), [directCall]);
	assert.deepEqual(compilePoppy(path.dirname(bin), lookup('C:bin')), [runnerCall]);
	const files = ['C:\\Work\\flowcpp.exe'];
	assert.deepEqual(compilePoppy('C:\\Work', lookup(`C:;"${bin}"`), files), [directCall]);
	assert.deepEqual(compilePoppy('C:\\Work', lookup(`C:\\;"${bin}"`), files), [runnerCall]);
});
