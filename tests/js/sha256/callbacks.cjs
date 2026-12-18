// flowc1 lib/math/crypto.flow js=hash-browser.js jslibrary=encodeSHA256,encodeSHA256WithError jslibraryobject=Hashes
// flowc1 lib/math/crypto.flow es6=hash-node.js nodejs=1 jslibrary=encodeSHA256,encodeSHA256WithError
// node tests/js/sha256/callbacks.cjs browser hash-browser.js
// node tests/js/sha256/callbacks.cjs node hash-node.js
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const vm = require('node:vm');
const fs = require('node:fs');
const { resolve } = require('node:path');
const tick = () => new Promise(done => setImmediate(done));
const digest = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

async function checkResult(api, ok) {
    const results = [];
    await new Promise(done => api.encodeSHA256WithError('abc',
        hash => { results.push(['ok', hash]); done(); },
        error => { results.push(['error', error]); done(); }));
    await tick();
    assert.equal(results.length, 1);
    if (ok) assert.deepEqual(results[0], ['ok', digest]);
    else {
        assert.equal(results[0][0], 'error');
        assert.match(results[0][1], /^Error: /);
        assert.equal(await new Promise(done => api.encodeSHA256('abc', done)), results[0][1]);
    }
}

async function checkThrow(api, isBrowser) {
    const thrown = new Error('consumer callback');
    const results = [];
    const call = () => api.encodeSHA256WithError('abc', hash => {
        results.push(['ok', hash]);
        throw thrown;
    }, error => results.push(['error', error]));
    if (isBrowser) {
        // The caller's exception rejects the final .then(); the hash itself succeeded.
        let rejection;
        const record = error => { rejection = error; };
        process.on('unhandledRejection', record);
        try {
            call();
            await tick();
            assert.deepEqual(results, [['ok', digest]]);
            assert.equal(rejection, thrown);
        } finally {
            process.off('unhandledRejection', record);
        }
    } else {
        let caught;
        try { call(); } catch (error) { caught = error; }
        assert.deepEqual(results, [['ok', digest]]);
        assert.equal(caught, thrown);
    }
}

async function main(target, bundle) {
    if (target === 'node') {
        const api = require(resolve(bundle));
        await checkResult(api, true);
        await checkThrow(api, false);
        const original = crypto.createHash;
        try {
            crypto.createHash = () => { throw new Error('provider unavailable'); };
            await checkResult(api, false);
            for (const result of [digest.toUpperCase(), digest.slice(1), digest + '0', digest.slice(0, 63) + 'g']) {
                crypto.createHash = () => ({ update() {}, digest: () => result });
                const calls = [];
                api.encodeSHA256WithError('abc', hash => calls.push(['ok', hash]), error => calls.push(['error', error]));
                assert.deepEqual(calls, [[result === digest.toUpperCase() ? 'ok' : 'error', result]]);
            }
        } finally {
            crypto.createHash = original;
        }
    } else {
        assert.equal(target, 'browser');
        // Globals read by the compiled browser runtime. No page or server is needed.
        const browser = {
            crypto: crypto.webcrypto, TextEncoder, console, navigator: { userAgent: '', platform: '' },
            location: { href: '', search: '' }, matchMedia: () => ({ matches: false }),
            localStorage: { getItem: () => null }, devicePixelRatio: 1,
            document: { createElement: () => ({ style: {}, offsetHeight: 96 }), body: { appendChild() {}, removeChild() {} } },
            getUserAgent: () => 'test', getVersion: () => '1', getBrowser: () => 'test',
            getResolution: () => '96x96', getDeviceType: () => 'desktop',
        };
        browser.window = browser;
        vm.runInNewContext(fs.readFileSync(bundle, 'utf8'), browser);
        const api = browser.Hashes;
        await checkResult(api, true);
        browser.crypto = { subtle: { digest: () => Promise.resolve(Uint8Array.from(Buffer.from(digest, 'hex')).buffer) } };
        await checkThrow(api, true);
        browser.crypto = { subtle: { digest: () => Promise.reject(new Error('provider unavailable')) } };
        await checkResult(api, false);
        browser.crypto = null;
        await checkResult(api, false);
    }
}

const timeout = setTimeout(() => { throw new Error('SHA-256 callback was not delivered'); }, 5000);
main(process.argv[2], process.argv[3]).catch(error => {
    console.error(error); process.exitCode = 1;
}).finally(() => clearTimeout(timeout));
