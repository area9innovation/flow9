// With Haxe and Node 18+: node --test tests/js/firebase_topics/client.test.js
const { before, after, test } = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');

let scratch, program;
before(() => {
  scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'firebase-topics-'));
  const output = path.join(scratch, 'client.js');
  execFileSync('haxe', [
    '-cp', 'platforms/js', '-cp', 'platforms/common/haxe', '-cp', __dirname,
    '-main', 'TopicClient', '-js', output
  ], { cwd: path.resolve(__dirname, '../../..'), stdio: 'pipe' });
  program = fs.readFileSync(output, 'utf8');
});
after(() => { if (scratch) fs.rmSync(scratch, { recursive: true, force: true }); });

function client(token) {
  const requests = [], logs = [];
  const context = vm.createContext({
    console: { log: (...args) => logs.push(args.join(' ')) },
    vapidKey: 'fixture-key',
    messagingStub: { getToken: async () => token },
    topicTransport: {
      httpRequest(url, post, headers, fields, onData, onError, onStatus) {
        requests.push({ url, post, headers: structuredClone(headers), fields: structuredClone(fields), onData, onError, onStatus });
      }
    }
  });
  vm.runInContext(program, context);
  return { subscribe: context.subscribe, unsubscribe: context.unsubscribe, logs, requests };
}

for (const operation of ['subscribe', 'unsubscribe']) {
  test(`${operation} sends just the topic POST fields and reports failures without request data`, async () => {
    const token = 'sample-device-token', topic = 'sample-news';
    const app = client(token);
    for (const status of [200, 403, 503]) {
      app[operation](topic);
      await Promise.resolve();
      assert.equal(app.requests.length, 1);
      const request = app.requests.pop();
      assert.equal(request.url, 'php/firebase/messaging.php');
      assert.equal(request.post, true);
      assert.deepEqual(request.headers, []);
      assert.equal(request.fields.length, 3);
      assert.deepEqual(Object.fromEntries(request.fields), { doSubscribe: String(operation === 'subscribe'), topic, token });
      request.onStatus(status);
      if (status === 200) {
        request.onData('fixture response');
        assert.deepEqual(app.logs, []);
      } else {
        request.onError(`fixture response for ${topic} and ${token}`);
        assert.equal(app.logs.length, 1);
        // Haxe trace can prefix the diagnostic with its source location.
        const diagnostic = app.logs.pop().replace(/^\S+\.hx:\d+:\s*/, '');
        assert.equal(diagnostic, `Firebase topic ${operation} request failed`);
      }
    }
  });
}

test('empty and missing tokens do not send a request', async () => {
  for (const token of ['', null]) {
    const app = client(token);
    app.subscribe('sample-news');
    app.unsubscribe('sample-news');
    await Promise.resolve();
    assert.deepEqual(app.requests, []);
  }
});
