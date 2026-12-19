// Run with Node, Haxe and hxnodejs: node --test test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const http = require('node:http');
const { EventEmitter } = require('node:events');
const { StringDecoder } = require('node:string_decoder');
const { execFileSync } = require('node:child_process');

test('Node validates the limit before dispatch and reports body failures once', t => {
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'flow-http-size-'));
	t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
	const root = path.resolve(__dirname, '../../..');
	const outFile = path.join(dir, 'runtime.js');
	execFileSync('haxe', ['-cp', __dirname, '-cp', 'platforms/js', '-cp', 'platforms/common/haxe',
		'-lib', 'hxnodejs', '-D', 'flow_nodejs', '-D', 'jsruntime', '-D', 'no-deprecation-warnings',
		'-dce', 'full', '-main', 'HttpSizeExports', '-js', outFile], { cwd: root, stdio: 'inherit' });
	const runtime = require(outFile);
	const setting = 'FLOW_HTTP_MAX_RESPONSE_BYTES';
	const original = process.env[setting];
	t.after(() => { if (original === undefined) delete process.env[setting]; else process.env[setting] = original; });
	const requests = [];
	t.mock.method(http, 'request', (options, respond) => {
		requests.push(respond);
		return Object.assign(new EventEmitter(), { write() {}, end() {}, abort() {} });
	});
	const url = 'http://example.test/form';
	const noop = () => {};
	function reply(statusCode, headers) {
		const response = Object.assign(new EventEmitter(), { statusCode, headers, destroy() { this.destroyed = true; } });
		requests.at(-1)(response);
		return response;
	}
	const clients = [
		(done, error) => runtime.plain(url, true, [], [['a', 'b']], done, error, noop),
		(done, error) => runtime.custom(url, 'POST', [], [], 'a=b', 'auto', (s, b) => s ? done(b) : error(b), true),
		(done, error, chunk) => runtime.stream(url, 'POST', [], [], 'a=b', 'auto', chunk, (s, b) => done(b), error, true, 0),
	];
	for (const start of clients) {
		function request(limit, chunk = noop) {
			const result = { done: [], errors: [] };
			process.env[setting] = limit;
			start(text => result.done.push(text), message => result.errors.push(message), chunk);
			return result;
		}
		const before = requests.length;
		assert.deepEqual(request('invalid'), { done: [], errors: ['Invalid ' + setting] });
		assert.equal(requests.length, before);

		const oversized = request('2', () => assert.fail('unexpected partial chunk'));
		const rejected = reply(200, { 'content-length': '3' });
		assert.equal(rejected.destroyed, true);
		assert.deepEqual(oversized.errors, ['HTTP response exceeds the configured byte limit']);
		rejected.emit('data', Buffer.from('a'));
		rejected.emit('end');
		rejected.emit('error', Error('closed'));
		assert.equal(oversized.errors.length, 1);
		assert.deepEqual(oversized.done, []);

		for (const scenario of ['exact', 'over', 'write', 'end']) {
			const result = request(scenario === 'over' ? '2' : '3');
			process.env[setting] = '0'; // A later change does not affect this request.
			const response = reply(200, scenario === 'exact' ? { 'content-length': '3' } : {});
			const decoderMock = ['write', 'end'].includes(scenario)
				? t.mock.method(StringDecoder.prototype, scenario, () => { throw Error('conversion failed'); }) : null;
			try {
				response.emit('data', Buffer.from([0xe2]));
				response.emit('data', Buffer.from([0x82, 0xac]));
				response.emit('end');
				response.emit('error', Error('closed'));
			} finally { decoderMock?.mock.restore(); }
			if (scenario === 'exact') assert.deepEqual(result, { done: ['€'], errors: [] });
			else { assert.equal(result.errors.length, 1); assert.deepEqual(result.done, []); }
		}
	}

	process.env[setting] = '2';
	for (const [method, status] of [['HEAD', 200], ['GET', 204], ['GET', 205], ['GET', 304]]) {
		const events = [];
		runtime.stream(url, method, [], [], '', 'auto', chunk => events.push(chunk),
			(s, text) => events.push([s, text]), error => events.push(error), true, 0);
		reply(status, { 'content-length': '3' }).emit('end');
		assert.deepEqual(events, [[status, '']]);
	}
});
