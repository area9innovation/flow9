const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const http = require('node:http');
const https = require('node:https');
const {duplexPair} = require('node:stream');
const {execFileSync} = require('node:child_process');

test('Node receives custom and streaming DELETE bodies', async t => {
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'flow-delete-'));
	t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
	const root = path.resolve(__dirname, '../../..');
	fs.copyFileSync(path.join(__dirname, 'client.flow'), path.join(dir, 'client.flow'));
	execFileSync(path.join(root, 'bin/flowc1'), ['client.flow', 'es6=client.js', 'nodejs=1',
		'jslibrary=sendDeleteFixture', `bin-dir=${path.join(root, 'bin')}`, `I=${path.join(root, 'lib')}`], {cwd: dir, stdio: 'inherit'});
	const client = require(path.join(dir, 'client.js'));
	const received = [];
	const server = http.createServer((req, res) => {
		const chunks = [];
		req.on('data', bytes => chunks.push(bytes));
		req.on('end', () => { received.push({body: Buffer.concat(chunks), headers: req.headers}); res.end('ok'); });
	});
	t.mock.method(https, 'request', (options, cb) => http.request({...options, protocol: 'http:', createConnection() {
		const [out, peer] = duplexPair();
		server.emit('connection', peer);
		return out;
	}}, cb));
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
