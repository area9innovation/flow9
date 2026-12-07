// flowc1 tests/js/webauthn/options.flow js=options-lib.js jslibrary=testCreate,testGet jslibraryobject=Options
// node tests/js/webauthn/callbacks.cjs options-lib.js
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const rawId = Uint8Array.of(251, 255).buffer;
const response = { attestationObject: rawId, clientDataJSON: rawId, authenticatorData: rawId, signature: rawId, userHandle: rawId };
const credential = { id: '-_8', type: 'public-key', rawId, response };
const requests = [];
const credentials = {
    async create({ publicKey }) { requests.push(['create', ...publicKey.user.id]); return credential; },
    async get({ publicKey }) { requests.push(['get', ...publicKey.allowCredentials[0].id]); return credential; },
};

// Provide the browser globals read by the Flow runtime during initialization.
const browser = {
    navigator: { userAgent: '', platform: '', credentials }, location: { href: '', search: '' },
    matchMedia: () => ({ matches: false }), localStorage: { getItem: () => null },
    document: { createElement: () => ({ style: {}, offsetHeight: 96 }), body: { appendChild() {}, removeChild() {} } },
    devicePixelRatio: 1, console,
    getUserAgent: () => 'test', getVersion: () => '1', getBrowser: () => 'test',
    getResolution: () => '96x96', getDeviceType: () => 'desktop',
};
browser.window = browser;
vm.runInNewContext(fs.readFileSync(process.argv[2], 'utf8'), browser);

async function check(call, id, expectedRequest) {
    const successes = [], errors = [];
    requests.length = 0;
    call(id, value => successes.push(value), message => errors.push(message));
    await new Promise(resolve => setImmediate(resolve));
    if (expectedRequest) {
        assert.deepEqual(requests, [expectedRequest]);
        assert.deepEqual(errors, []);
        assert.equal(successes.length, 1);
        assert.equal(JSON.parse(successes[0]).rawId, '-_8');
    } else {
        assert.deepEqual(requests, []);
        assert.deepEqual(successes, []);
        assert.equal(errors.length, 1);
        assert.ok(typeof errors[0] === 'string' && errors[0].length > 0);
    }
}

async function main() {
    const { testCreate, testGet } = browser.Options;
    await check(testCreate, 'A~', null);
    await check(testGet, 'A~', null);
    await check(testCreate, '-_8', ['create', 251, 255]);
    await check(testCreate, '+/8=', ['create', 251, 255]);
    await check(testGet, '-_8', ['get', 251, 255]);
}
main().catch(error => { console.error(error); process.exitCode = 1; });
