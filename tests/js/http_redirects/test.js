// Run with the Flow JS toolchain: node --test test.js. All HTTP requests stay in memory.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const https = require('node:https');
const { EventEmitter } = require('node:events');
const { execFileSync } = require('node:child_process');

test('Flow streaming redirects preserve same-origin requests and release the running count once', t => {
	const root = path.resolve(__dirname, '../../..');
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'flow-http-redirect-'));
	t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
	fs.copyFileSync(path.join(__dirname, 'requests.flow'), path.join(dir, 'requests.flow'));
	execFileSync(path.join(root, 'bin/flowc1'), ['requests.flow', 'es6=client.js', 'nodejs=1',
		'jslibrary=startStream,pendingCount', `I=${path.join(root, 'lib')}`, `bin-dir=${path.join(root, 'bin')}`],
		{ cwd: dir, stdio: 'inherit' });
	const requests = [];
	t.mock.method(https, 'request', (options, respond) => {
		const req = Object.assign(new EventEmitter(), { options, respond, aborts: 0, body: '',
			write(body) { this.body += body; }, end() {}, abort() { this.aborts++; } });
		requests.push(req);
		return req;
	});
	const client = require(path.join(dir, 'client.js'));
	function reply(statusCode, headers) {
		const response = Object.assign(new EventEmitter(), { statusCode, headers, setEncoding() {},
			resume() { this.resumed = true; }, destroy() { this.destroyed = true; } });
		requests.at(-1).respond(response);
		return response;
	}
	function start(post) {
		assert.equal(client.pendingCount(), 0);
		const events = [];
		const cancel = client.startStream('https://[0:0:0:0:0:0:0:1]/a', post,
			(status, text) => events.push([status, text]), error => events.push(error));
		assert.equal(client.pendingCount(), 1);
		return { cancel, events };
	}
	for (const post of [true, false]) {
		const { cancel, events } = start(post);
		const first = requests.at(-1);
		const hop = reply(301, { location: '/next', 'content-length': '0' });
		assert.equal(hop.resumed, true);
		assert.ok(!hop.destroyed);
		first.emit('error', Error('previous hop closed'));
		assert.equal(client.pendingCount(), 1);
		assert.deepEqual(events, []);
		const req = requests.at(-1);
		assert.equal(req.options.path, '/next');
		assert.equal(req.options.headers['X-Format'], 'text');
		assert.equal(req.body, post ? 'note' : '');
		const res = reply(200, {});
		res.emit('data', Buffer.from('ok'));
		res.emit('end');
		cancel();
		assert.equal(client.pendingCount(), 0);
		assert.equal(req.aborts, 0);
		assert.deepEqual(events, [[200, 'ok']]);
	}
	const read = start(false);
	const first = requests.at(-1);
	const hop = reply(302, { location: 'https://cdn.example.test/next' });
	assert.equal(hop.destroyed, true);
	const next = requests.at(-1);
	assert.deepEqual(next.options.headers, {});
	read.cancel(); read.cancel();
	next.emit('error', Error('closed'));
	assert.deepEqual([first.aborts, next.aborts, client.pendingCount()], [0, 1, 0]);
	assert.deepEqual(read.events, []);
	const update = start(true);
	const count = requests.length;
	reply(301, { location: 'https://cdn.example.test/next' });
	update.cancel();
	assert.equal(requests.length, count);
	assert.equal(client.pendingCount(), 0);
	assert.equal(update.events.length, 1);
});
