const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const http = require('node:http');
const https = require('node:https');
const {duplexPair} = require('node:stream');
const {execFileSync} = require('node:child_process');

test('Node receives ordered GET and form fields and custom and streaming DELETE bodies', async t => {
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'flow-delete-'));
	t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
	const root = path.resolve(__dirname, '../../..');
	fs.copyFileSync(path.join(__dirname, 'client.flow'), path.join(dir, 'client.flow'));
	execFileSync(path.join(root, 'bin/flowc1'), ['client.flow', 'es6=client.js', 'nodejs=1',
		'jslibrary=sendDeleteFixture,sendPairsFixture', `bin-dir=${path.join(root, 'bin')}`, `I=${path.join(root, 'lib')}`], {cwd: dir, stdio: 'inherit'});
	const client = require(path.join(dir, 'client.js'));
	const received = [];
	const server = http.createServer((req, res) => {
		const chunks = [];
		req.on('data', bytes => chunks.push(bytes));
		req.on('end', () => { received.push({url: req.url, body: Buffer.concat(chunks), headers: req.headers}); res.end('ok'); });
	});
	t.mock.method(https, 'request', (options, cb) => http.request({...options, protocol: 'http:', createConnection() {
		const [out, peer] = duplexPair();
		server.emit('connection', peer);
		return out;
	}}, cb));
	await t.test('send the exact host and preserve the parsed path', async () => {
		for (const [host, path, expected] of [
			['fixture.invalid', '/form', '/form?'],
			['fixture.invalid', '/a/../b?old=1', '/a/../b?old=1&'],
			['fixture.invalid', '/a b?old=1#toc', '/a%20b?old=1&'],
			['fixture.invalid:443', '/a?old=1#toc', '/a?old=1&'],
			['fixture.invalid:65535', '/a/../b?old=1#toc', '/a/../b?old=1&'],
			['fixture.invalid:8080', '/b#toc', '/b?'],
			['fixture.invalid:8080', '/c%20d', '/c%20d?'],
			['fixture.invalid.test', '/other', '/other?']
		]) {
			const url = 'https://' + host + path;
			assert.equal(await new Promise(done => client.sendPairsFixture(url, false, [['a+b', 'é']], done)), 'ok');
			const req = received.shift();
			assert.equal(req.url, expected + 'a%2Bb=%C3%A9');
			// The test redirects HTTPS over plain HTTP, where 443 isn't the default.
			assert.equal(req.headers.host, host.includes(':') ? host : host + ':443');
			assert.equal(req.body.length, 0);
		}
	});
	await t.test('ordered pairs match encodeURIComponent across chunks', async () => {
		const send = (pairs, done) => client.sendPairsFixture('https://fixture.invalid/form', true, pairs, done);
		const ascii = Array.from({length: 128}, (_, i) => String.fromCharCode(i)).join('');
		const edge = '\u0080\u07ff\u0800\ud7ff\ue000\uffff😀';
		const pairs = [['', ''], [ascii, edge], [edge, ascii], ['tag', 'first'],
			...Array.from(ascii, ch => [ch, edge]), ['中'.repeat(64), ''], ['tag', 'second'], ['%', 'x'.repeat(8192)], [edge, '+&=']];
		async function check(fields) {
			const expected = fields.map(([k, v]) => encodeURIComponent(k) + '=' + encodeURIComponent(v)).join('&');
			assert.equal(await new Promise(done => send(fields, done)), 'ok');
			assert.equal(received.shift().body.toString(), expected);
		}
		await check(pairs);
		await check(Array(32768).fill(['tag', 'a+b']));
		for (const invalid of [['\ud800x', ''], ['', 'x\udc00y']]) {
			assert.throws(() => send([...pairs.slice(0, 10), invalid], () => {}), URIError);
		}
		await check(pairs);
	});
	for (const streaming of [false, true]) for (const raw of [false, true]) {
		const bytes = Buffer.from(raw ? 'note=é😀' : 'leaf=a%20b&leaf=%25%2B');
		for (const fields of [[], [['cOnTeNt-LeNgTh', String(bytes.length)]], [['transfer-encoding', 'chunked'], ['content-type', 'application/custom']]]) {
			assert.equal(await new Promise(done => client.sendDeleteFixture(raw, streaming, fields, done)), 200);
			const {body, headers} = received.shift();
			assert.deepEqual(body, bytes);
			if (fields[0]?.[0] === 'transfer-encoding') {
				assert.equal(headers['transfer-encoding'], 'chunked');
				assert.equal(headers['content-length'], undefined);
				assert.equal(headers['content-type'], 'application/custom');
			} else {
				assert.equal(headers['content-length'], String(bytes.length));
				assert.equal(headers['transfer-encoding'], undefined);
				if (!raw) assert.equal(headers['content-type'], 'application/x-www-form-urlencoded');
			}
		}
	}
});
