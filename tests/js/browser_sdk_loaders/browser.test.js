// With Haxe, Playwright and Chrome: node --test tests/js/browser_sdk_loaders/browser.test.js
const { before, after, test } = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');
const { chromium } = require('playwright');

const root = path.resolve(__dirname, '../../..');
const math = fs.readFileSync(path.join(root, 'www/js/mathjax/tex-chtml.js'));
const worker = `
  let finish;
  const install = new Promise((resolve, reject) => { finish = ok => ok ? resolve() : reject('test install failure'); });
  self.addEventListener('install', event => event.waitUntil(install));
  self.addEventListener('message', event => finish(event.data));`;

let browser, server, origin, scratch;
before(async () => {
  scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'sdk-loaders-'));
  const js = path.join(scratch, 'page.js');
  execFileSync('haxe', ['-cp', 'platforms/js', '-cp', 'platforms/common/haxe', '-cp', __dirname, '-main', 'LoaderPage', '-js', js],
    { cwd: root, stdio: 'pipe' });
  const assets = {
    '/page.js': fs.readFileSync(js),
    '/js/firebase/firebase-messaging-sw.js': worker,
    '/js/firebase/firebase-config.js': `const firebaseConfig = {}; const vapidKey = 'configured-test-key'; window.configLoads++;`
  };
  server = http.createServer((req, res) => {
    if (req.url === '/') {
      res.setHeader('Content-Type', 'text/html');
      res.end('<!doctype html><body><script src="/page.js"></script>');
    } else if (Object.hasOwn(assets, req.url)) {
      res.setHeader('Content-Type', 'application/javascript');
      res.end(assets[req.url]);
    } else res.writeHead(404).end();
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  origin = `http://127.0.0.1:${server.address().port}`;
  browser = await chromium.launch({ channel: 'chrome' });
});
after(async () => {
  if (browser) await browser.close();
  if (server) await new Promise(resolve => server.close(resolve));
  if (scratch) fs.rmSync(scratch, { recursive: true, force: true });
});

async function openPage(t) {
  const page = await browser.newPage();
  t.after(() => page.close());
  page.setDefaultTimeout(8000);
  await page.route('**/*', route => new URL(route.request().url()).origin === origin ? route.continue() : route.abort());
  await page.goto(origin);
  return page;
}

const script = body => ({ contentType: 'application/javascript', headers: {'Access-Control-Allow-Origin': '*'}, body });
const failure = (page, sdk) => page.waitForEvent('console', {predicate: msg => msg.text().includes(sdk + ' initialization failed')});

test('MathJax shares one pinned load, rejects mismatched bytes and retries with the latest text', async t => {
  const page = await openPage(t);
  let attempts = 0;
  await page.route('https://cdn.jsdelivr.net/npm/mathjax@3.2.2/es5/tex-chtml.js', route =>
    route.fulfill(script(++attempts === 1 ? 'window.unverified = true;' : math)));
  const failed = failure(page, 'MathJax');
  await page.evaluate(() => { window.clip = makeMath('a'); makeMath('x'); });
  await failed;
  assert.equal(await page.evaluate(() => window.unverified), undefined);
  assert.equal(await page.locator('#MathJax-script').count(), 0);
  await page.evaluate(() => { updateMath(clip, 'a'); updateMath(clip, 'b'); });
  await page.waitForFunction(() => clip.resizes === 1 && clip.nativeWidget.querySelector('.mjx-c1D44F'));
  assert.equal(await page.locator('#MathJax-script').count(), 1);
  assert.equal(attempts, 2);

  // The initial subscription emits synchronously, even when the engine is warm.
  await page.evaluate(() => {
    window.clips = [makeMath('a'), makeMath('a'), makeMath('a')];
    updateMath(clips[1], 'a');
    updateMath(clips[2], 'b');
  });
  await page.waitForFunction(() => clips.every(c => c.resizes > 0));
  assert.deepEqual(await page.evaluate(() => clips.map(c => [
    c.resizes, c.nativeWidget.querySelectorAll('mjx-container').length,
    c.nativeWidget.querySelectorAll('.mjx-c1D44E').length, c.nativeWidget.querySelectorAll('.mjx-c1D44F').length
  ])), [[1, 1, 1, 0], [1, 1, 1, 0], [1, 1, 0, 1]]);
});

test('MathJax waits for startup and ignores recursively destroyed clips through deferred resize', async t => {
  const page = await openPage(t);
  await page.evaluate(() => {
    window.converted = []; window.finish = {}; window.clears = 0;
    window.MathJax = {
      startup: {promise: new Promise(resolve => window.start = resolve), document: {clear() { clears++; }, updateDocument() {}}},
      texReset() {}, getMetricsFor() {},
      tex2chtmlPromise(text) {
        converted.push(text);
        return new Promise(resolve => finish[text] = () => resolve(document.createElement('span')));
      }
    };
    const removed = makeMath('removed');
    removed.destroy(); updateMath(removed, 'stale');
    window.clip = makeMath('a'); window.output = clip.nativeWidget;
    updateMath(clip, 'b');
    window.sizing = makeMath('c'); window.sizedOutput = sizing.nativeWidget;
  });
  assert.deepEqual(await page.evaluate(() => converted), []);
  await page.evaluate(() => start());
  await page.waitForFunction(() => finish.b && finish.c);
  const result = await page.evaluate(async () => {
    clip.destroy(); finish.b();
    finish.c();
    await Promise.resolve(); // c was appended, but its resize timer hasn't fired yet.
    sizing.destroy();
    await new Promise(resolve => setTimeout(resolve, 0));
    return [converted, clears, output.childElementCount, clip.resizes, sizedOutput.childElementCount, sizing.resizes];
  });
  assert.deepEqual(result, [['b', 'c'], 1, 0, 0, 1, 0]);
});

test('both pinned Firebase scripts reject mismatched bytes without reporting readiness', async t => {
  const page = await openPage(t);
  const requests = [];
  await page.route('https://www.gstatic.com/firebasejs/11.9.1/*', route => {
    requests.push(route.request().url().split('/').pop());
    return route.fulfill(script('window.unverified = true;'));
  });
  const failed = failure(page, 'Firebase');
  await page.evaluate(() => { window.ready = 0; initFirebase(() => ready++); });
  await failed;
  const retry = failure(page, 'Firebase');
  await page.evaluate(() => { window.firebase = { apps: [{name: '[DEFAULT]'}] }; initFirebase(() => ready++); });
  await retry;
  assert.deepEqual(requests, ['firebase-app-compat.js', 'firebase-messaging-compat.js']);
  assert.deepEqual(await page.evaluate(() => [ready, !!window.unverified]), [0, false]);
});

test('concurrent Firebase callers wait for activation, then subscribe after a failed install and retry', async t => {
  const page = await openPage(t);
  await page.evaluate(() => {
    window.configLoads = 0; window.ready = 0; window.subscribed = 0; window.registrations = 0;
    const register = navigator.serviceWorker.register.bind(navigator.serviceWorker);
    navigator.serviceWorker.register = async url => {
      const registration = await register(url);
      window.registration = registration; registrations++;
      return registration;
    };
    window.firebase = {
      apps: [{name: '[DEFAULT]'}],
      initializeApp() { throw new Error('default app is already initialized'); },
      messaging: () => ({onMessage() {}, getToken: async options => options.vapidKey})
    };
    window.start = () => initFirebase(() => {
      ready++;
      subscribeBackground(10, () => subscribed++, msg => { throw new Error(msg); });
    });
    start(); start();
  });
  await page.waitForFunction(() => window.registration?.installing);
  assert.equal(await page.evaluate(() => ready), 0);
  const failed = failure(page, 'Firebase');
  await page.evaluate(() => registration.installing.postMessage(false));
  await failed;
  await page.evaluate(() => { start(); start(); });
  await page.waitForFunction(() => registrations === 2 && registration.installing);
  assert.equal(await page.evaluate(() => ready), 0);
  await page.evaluate(() => registration.installing.postMessage(true));
  await page.waitForFunction(() => subscribed === 2);
  assert.deepEqual(await page.evaluate(() => [ready, configLoads, registration.active.state]), [2, 1, 'activated']);
  assert.equal(await page.evaluate(() => new Promise(getToken)), 'configured-test-key');
});
