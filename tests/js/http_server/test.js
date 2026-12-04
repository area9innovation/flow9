// From the repository root:
//   bin/flowc1 server=0 nodejs=1 es6=server-test.js tests/js/http_server/server.flow
//   node tests/js/http_server/test.js ./server-test.js
const assert = require('node:assert/strict');
const http = require('node:http');
const path = require('node:path');
const { PassThrough } = require('node:stream');
const { setImmediate } = require('node:timers/promises');

// Capture the real HTTP server's listener without opening a port.
let server;
let closeCalls = 0;
http.Server.prototype.listen = function(port, onOpen) {
	server = this;
	onOpen();
};
http.Server.prototype.close = function() { closeCalls++; };
require(path.resolve(process.argv[2]));

function startRequest(url, rawHeaders = []) {
	const request = Object.assign(new PassThrough(), { url, method: 'POST', rawHeaders });
	const response = {
		headers: {}, bodies: [],
		setHeader(name, values) { this.headers[name] = values; },
		end(body) { this.bodies.push(body); },
		destroy() { this.destroyed = true; }
	};
	server.emit('request', request, response);
	return { request, response };
}

async function check() {
	const interrupted = startRequest('/echo');
	interrupted.request.write('first');
	interrupted.request.destroy(new Error('cancelled'));
	await setImmediate();
	assert.deepEqual(interrupted.response.bodies, []);

	const empty = startRequest('/echo');
	empty.request.end();
	await setImmediate();
	assert.deepEqual(empty.response.bodies, ['']);
	assert.deepEqual(empty.response.headers['X-Request-Headers'], ['']);

	const { request, response } = startRequest('/close', ['X-Demo', 'one', 'x-Demo', 'two']);
	const text = 'a🌱b';
	const bytes = Buffer.from(text);
	request.write(bytes.subarray(0, 2)); // split inside the UTF-8 character
	await setImmediate();
	assert.deepEqual(response.bodies, []);
	assert.equal(closeCalls, 0);
	request.end(bytes.subarray(2));
	await setImmediate();
	assert.deepEqual(response.bodies, [text]);
	assert.equal(response.statusCode, 200);
	assert.deepEqual(response.headers['X-Request-Headers'], ['X-Demo:one;x-Demo:two']);
	assert.equal(closeCalls, 1);
	console.log('Node HTTP request and close checks passed');
}

check().catch(error => { console.error(error); process.exitCode = 1; });
