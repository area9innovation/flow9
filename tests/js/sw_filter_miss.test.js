// Run offline with Node 18+: node --test tests/js/sw_filter_miss.test.js
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');

const endpoint = 'https://example.invalid/catalog.php';
const icon = 'https://example.invalid/icon.png';

function loadWorker(file, fetch) {
  const listeners = {};
  const lookups = [];
  const worker = vm.createContext({
    URL, Request, Response, Headers, fetch,
    self: {
      location: { href: 'https://example.invalid/sw.js' },
      addEventListener: (name, listener) => { listeners[name] = listener; }
    },
    navigator: { onLine: true },
    caches: {
      async match(request) {
        lookups.push(request.url);
        if (request.url === icon) return new Response('cached icon');
      }
    },
    indexedDB: { open: () => ({}) },
    // Leave the periodic reconnection check pending.
    setInterval: () => 1
  });
  vm.runInContext(fs.readFileSync(path.resolve(__dirname, '../..', file), 'utf8'), worker);
  worker.swIndexedDb.initDb({});
  worker.cacheMode.UseOnlyCacheInOffline = true;
  worker.requestsCacheFilterSimple = [{
    url: endpoint,
    methods: ['get', 'post'].map(method => ({
      method, parameters: [{ keyValues: [{ key: 'kind', value: 'book' }], ignoreKeys: [] }]
    }))
  }];
  return {
    lookups,
    request(request) {
      let result;
      listeners.fetch({ request, respondWith(response) { result = response; } });
      assert.ok(result, 'worker handles this filter candidate');
      return result;
    },
    report(action) {
      return new Promise(resolve => listeners.message({ data: { action }, ports: [{ postMessage: resolve }] }));
    }
  };
}

for (const file of ['www_source/sw.js', 'www/sw.min.js']) {
  test(`${file}: network-only filter misses retain timings`, async () => {
    const worker = loadWorker(file, async () => new Response('from network'));
    const response = await worker.request(new Request(endpoint, { method: 'POST', body: 'kind=lamp&operation=list' }));
    assert.equal(await response.text(), 'from network');
    assert.deepEqual(worker.lookups, []);
    const { data: timings } = await worker.report('get_timings');
    assert.equal(timings.length, 1);
    assert.equal(timings[0].name, 'catalog.php');
    assert.equal(timings[0].operation[0], 'list');
    assert.ok(timings[0].duration >= 0);
    assert.ok(timings[0].steps.some(step => step.name === 'fetch'));
    assert.equal((await worker.report('get_requests_stats')).data.fromNetwork, 1);
  });

  test(`${file}: failed filter misses trigger offline cache use`, async () => {
    let attempts = 0;
    const worker = loadWorker(file, async () => {
      attempts++;
      throw new Error('network unavailable');
    });
    for (let i = 0; i < 8; i++) {
      await assert.rejects(worker.request(new Request(endpoint + '?kind=lamp')));
    }
    assert.deepEqual(worker.lookups, []);
    assert.ok(attempts > 0 && attempts < 8, 'network attempts stop while navigator.onLine is still true');
    const { data: stats } = await worker.report('get_requests_stats');
    assert.equal(stats.failed, 8);
    const offlineAttempts = attempts;
    const response = await worker.request(new Request(icon));
    assert.equal(await response.text(), 'cached icon');
    assert.equal(attempts, offlineAttempts);
    assert.deepEqual(worker.lookups, [icon]);
  });
}
