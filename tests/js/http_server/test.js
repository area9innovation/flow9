// From the repository root:
//   bin/flowc1 server=0 nodejs=1 es6=server-test.js tests/js/http_server/server.flow
//   node tests/js/http_server/test.js ./server-test.js
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const { PassThrough } = require('node:stream');
const { setImmediate } = require('node:timers/promises');
const vm = require('node:vm');

const program = fs.readFileSync(process.argv[2], 'utf8');

// Run the compiled Flow fixture with its own environment and an unbound HTTP server.
function startFixture({ byteLimit, stringCapacity, tls = false, listenError = false } = {}) {
	const fixture = { log: [], closeCalls: 0 };
	const env = byteLimit === undefined ? {} : { FLOW_NODE_HTTP_MAX_BODY_BYTES: byteLimit };
	const context = {
		console, Buffer,
		process: {
			env, argv: ['node', 'server-test.js', 'tls=' + Number(tls)],
			stdout: { write(s) { fixture.log.push(s.trimEnd()); } }
		},
		require(name) {
			if (name === 'buffer' && stringCapacity !== undefined) {
				return { ...require(name), constants: { MAX_STRING_LENGTH: stringCapacity } };
			}
			if (name !== 'http') return require(name);
			return {
				...http,
				createServer(listener) {
					const server = http.createServer(listener);
					fixture.server = server;
					server.listen = (port, onOpen) => process.nextTick(() => {
						if (listenError) server.emit('error', new Error('could not listen'));
						else onOpen();
					});
					server.close = () => { fixture.closeCalls++; };
					return server;
				}
			};
		}
	};
	context.global = context;
	vm.runInNewContext(program, context);
	return fixture;
}

function startRequest(fixture, url, rawHeaders = []) {
	const request = Object.assign(new PassThrough(), { url, method: 'POST', rawHeaders });
	const response = {
		headers: {}, bodies: [],
		setHeader(name, values) { this.headers[name] = Array.from(values); },
		end(body) { this.bodies.push(body); },
		destroy() { this.destroyed = true; }
	};
	fixture.server.emit('request', request, response);
	return { request, response };
}

async function check() {
	const fixture = startFixture({ byteLimit: '6' });
	const failedListen = startFixture({ listenError: true });
	const failedTls = startFixture({ tls: true }); // the Flow fixture supplies an empty PFX path
	const invalidLimit = startFixture({ byteLimit: '6KiB' });
	await setImmediate();
	assert.deepEqual(fixture.log, ['opened']);
	assert.equal(fixture.server.listenerCount('error'), 0);
	assert.deepEqual(failedListen.log, ['open error: could not listen']);
	assert.equal(failedTls.log.length, 1);
	assert.match(failedTls.log[0], /^open error: .*ENOENT/);
	assert.equal(invalidLimit.log.length, 1);
	assert.match(invalidLimit.log[0], /^open error: .*FLOW_NODE_HTTP_MAX_BODY_BYTES/);
	assert.equal(invalidLimit.server, undefined);

	const interrupted = startRequest(fixture, '/echo');
	interrupted.request.write('first');
	interrupted.request.destroy(new Error('cancelled'));
	await setImmediate();
	assert.deepEqual(interrupted.response.bodies, []);

	const empty = startRequest(fixture, '/echo');
	empty.request.end();
	await setImmediate();
	assert.deepEqual(empty.response.bodies, ['']);
	assert.deepEqual(empty.response.headers['X-Request-Headers'], ['']);

	// Five bytes: one short of the limit. A trailing incomplete sequence decodes to U+FFFD.
	const below = startRequest(fixture, '/echo', ['Content-Type', 'application/octet-stream']);
	below.request.end(Buffer.from([0x61, 0x62, 0x63, 0x64, 0xC2]));
	await setImmediate();
	assert.deepEqual(below.response.bodies, ['abcd\uFFFD']);

	// No declared length. Reject as soon as the seventh byte arrives, once, without dispatch.
	const over = startRequest(fixture, '/close');
	over.request.write('a🌱');
	over.request.write('bc');
	await setImmediate();
	assert.equal(over.response.statusCode, 413);
	assert.deepEqual(over.response.bodies, ['']);
	over.request.end('d');
	await setImmediate();
	assert.deepEqual(over.response.bodies, ['']);
	assert.equal(fixture.closeCalls, 0);

	const uncapped = startRequest(startFixture(), '/echo');
	uncapped.request.end('a🌱bc');
	await setImmediate();
	assert.deepEqual(uncapped.response.bodies, ['a🌱bc']);

	const zeroLimit = startFixture({ byteLimit: '0' });
	const zero = startRequest(zeroLimit, '/echo');
	const one = startRequest(zeroLimit, '/echo');
	zero.request.end();
	one.request.end('a');
	await setImmediate();
	assert.equal(zero.response.statusCode, 200);
	assert.equal(one.response.statusCode, 413);

	// String capacity is separate: these four bytes fit the byte budget, but even
	// the replacement character from flushing the final fragment must fit the string.
	const shortString = startRequest(startFixture({ byteLimit: '6', stringCapacity: 3 }), '/echo');
	shortString.request.end(Buffer.from([0x61, 0x62, 0x63, 0xC2]));
	await setImmediate();
	assert.equal(shortString.response.statusCode, 413);
	assert.deepEqual(shortString.response.bodies, ['']);

	// Exactly six bytes across two chunks, with a split inside a UTF-8 character.
	const { request, response } = startRequest(fixture, '/close', ['X-Demo', 'one', 'x-Demo', 'two']);
	const text = 'a🌱b';
	const bytes = Buffer.from(text);
	request.write(bytes.subarray(0, 2)); // split inside the UTF-8 character
	await setImmediate();
	assert.deepEqual(response.bodies, []);
	assert.equal(fixture.closeCalls, 0);
	request.end(bytes.subarray(2));
	await setImmediate();
	assert.deepEqual(response.bodies, [text]);
	assert.equal(response.statusCode, 200);
	assert.deepEqual(response.headers['X-Request-Headers'], ['X-Demo:one;x-Demo:two']);
	assert.equal(fixture.closeCalls, 1);
	console.log('Node HTTP startup, request-body and close checks passed');
}

check().catch(error => { console.error(error); process.exitCode = 1; });
