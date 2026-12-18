// With Haxe, Playwright and Chrome: node --test tests/js/browser_sdk_loaders/browser.test.js
// Only loopback fixture assets are served. No Firebase account or push delivery is used.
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
  self.addEventListener('message', event => {
    if (typeof event.data === 'boolean') finish(event.data);
    if (event.data.action === 'subscribe_on_messages') event.ports[0].postMessage({action: event.data.action, status: 'OK'});
  });`;

let browser, server, origin, scratch;
before(async () => {
  scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'sdk-loaders-'));
  const js = path.join(scratch, 'page.js');
  execFileSync('haxe', ['-cp', 'platforms/js', '-cp', 'platforms/common/haxe', '-cp', __dirname, '-main', 'LoaderPage', '-js', js],
    { cwd: root, stdio: 'pipe' });
  const assets = {
    '/page.js': fs.readFileSync(js),
    '/js/firebase/firebase-messaging-sw.js': worker,
    '/js/firebase/firebase-config.js': `const firebaseConfig = { projectId: 'site-project' }; const vapidKey = 'configured-test-key'; if (typeof window !== 'undefined') window.configLoads++;`,
    '/js/firebase/firebase-config-reader.js': fs.readFileSync(path.join(root, 'www/js/firebase/firebase-config-reader.js')),
    '/host-math.js': math
  };
  server = http.createServer((req, res) => {
    const url = new URL(req.url, 'http://localhost');
    res.setHeader('Cache-Control', 'no-store');
    if (url.pathname === '/') {
      res.setHeader('Content-Type', 'text/html');
      res.setHeader('Content-Security-Policy', "script-src 'self' 'unsafe-inline'");
      const hostFirst = url.searchParams.has('failedHost');
      res.end('<!doctype html><body>' + (hostFirst ? '<script id="MathJax-script" nonce="host" src="/host-math.js"></script>' : '') +
        '<script src="/page.js"></script>' + (hostFirst ? '<script>window.clip = makeMath("x");</script>' : ''));
    } else if (Object.hasOwn(assets, url.pathname)) {
      res.setHeader('Content-Type', 'application/javascript');
      res.end(assets[url.pathname]);
    } else {
      res.writeHead(404).end();
    }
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
  return page;
}

test('a warm constructor and synchronous initial emission render only the latest formula once', async t => {
  const page = await openPage(t);
  await page.goto(origin);
  await page.addScriptTag({url: origin + '/host-math.js'});
  await page.evaluate(() => { window.first = makeMath('x'); });
  await page.waitForFunction(() => first.resizes === 1);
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

for (const wait of ['host script', 'startup promise']) {
  test(`disposed clips are collectible while waiting for the ${wait}`, async t => {
    const page = await openPage(t);
    await page.goto(origin);
    if (wait === 'host script') {
      await page.evaluate(() => {
        const tag = document.createElement('script');
        tag.id = 'MathJax-script'; document.head.appendChild(tag);
      });
    } else {
      await page.addScriptTag({url: origin + '/host-math.js'});
      await page.evaluate(async () => {
        await MathJax.startup.promise;
        const engine = MathJax;
        window.MathJax = {startup: {promise: new Promise(resolve => {
          window.resume = () => { window.MathJax = engine; resolve(); };
        })}};
      });
    }
    await page.evaluate(() => { window.live = makeMath('a'); window.disposed = []; });
    const cdp = await page.context().newCDPSession(page);
    for (let batch = 0; batch < 4; batch++) {
      await page.evaluate(() => {
        for (let i = 0; i < 128; i++) {
          const clip = makeMath('x');
          disposed.push(new WeakRef(clip));
          if (i % 2) clip.destroy();
          else {
            // A native form can remove its child and unsubscribe without destroying it.
            clip.nativeWidget.dispatchEvent(new Event('removed'));
            clip.nativeWidget.remove();
          }
        }
      });
      await cdp.send('HeapProfiler.collectGarbage');
      assert.equal(await page.evaluate(() => disposed.filter(ref => ref.deref()).length), 0);
    }
    await page.evaluate(() => {
      live.nativeWidget.dispatchEvent(new Event('removed'));
      updateMath(live, 'b');
      live.nativeWidget.dispatchEvent(new Event('added'));
      if (window.resume) resume(); else document.getElementById('MathJax-script').src = '/host-math.js';
    });
    await page.waitForFunction(() => live.resizes === 1 && live.nativeWidget.querySelector('.mjx-c1D44F'));
    assert.equal(await page.locator('mjx-container').count(), 1);
  });
}

test('a host MathJax tag inserted after page load owns the pending clips', async t => {
  const page = await openPage(t);
  await page.goto(origin);
  let captured;
  const pending = new Promise(resolve => { captured = resolve; });
  await page.route('**/host-math.js', route => captured(route));
  await page.evaluate(() => {
    const script = document.createElement('script');
    script.id = 'MathJax-script'; script.src = '/host-math.js'; document.head.appendChild(script);
    window.clip = makeMath('first'); updateMath(clip, 'latest'); makeMath('other');
  });
  await (await pending).fulfill({ contentType: 'application/javascript', body: math });
  await page.waitForFunction(() => document.querySelectorAll('mjx-container').length === 2);
  assert.deepEqual(await page.locator('#MathJax-script').evaluateAll(tags => tags.map(t => t.getAttribute('src'))), ['/host-math.js']);
});

test('an edit retries the same host source after its error preceded Flow startup', async t => {
  const page = await openPage(t);
  let attempts = 0;
  await page.route('**/host-math.js', route => ++attempts === 1 ? route.abort() : route.fulfill({ contentType: 'application/javascript', body: math }));
  await page.clock.install();
  await page.goto(origin + '/?failedHost');
  const terminal = page.waitForEvent('console', {predicate: msg => msg.text().includes('MathJax initialization failed')});
  await page.clock.fastForward(31000);
  await terminal;
  await page.evaluate(() => updateMath(clip, 'retry'));
  await page.waitForSelector('mjx-container');
  assert.equal(attempts, 2);
  assert.equal(await page.locator('#MathJax-script').evaluate(tag => tag.nonce), 'host');
});

test('a slow successful host script renders the latest live clip once after the recovery deadline', async t => {
  const page = await openPage(t);
  await page.goto(origin);
  await page.clock.install();
  let captured, requests = 0;
  const pending = new Promise(resolve => { captured = resolve; });
  await page.route('**/host-math.js', route => { requests++; captured(route); });
  await page.evaluate(() => {
    const script = document.createElement('script');
    script.id = 'MathJax-script'; script.src = '/host-math.js'; document.head.appendChild(script);
    window.clip = makeMath('a'); updateMath(clip, 'b');
    window.disposed = makeMath('gone'); disposed.destroyed = true;
  });
  const route = await pending;
  await page.clock.fastForward(31000);
  await route.fulfill({ contentType: 'application/javascript', body: math });
  await page.waitForFunction(() => clip.nativeWidget.querySelector('mjx-c.mjx-c1D44F')); // italic b
  assert.equal(await page.locator('mjx-container').count(), 1);
  assert.equal(await page.evaluate(() => disposed.nativeWidget.childElementCount), 0);
  assert.equal(requests, 1);
});

test('a host error before the first clip retries without losing an edit', async t => {
  const page = await openPage(t);
  await page.goto(origin);
  await page.clock.install();
  let attempts = 0;
  await page.route('**/host-math.js', route => ++attempts === 1 ? route.abort() : route.fulfill({ contentType: 'application/javascript', body: math }));
  await page.evaluate(() => new Promise(resolve => {
    const script = document.createElement('script');
    script.id = 'MathJax-script'; script.src = '/host-math.js'; script.nonce = 'host';
    script.onerror = resolve; document.head.appendChild(script);
  }));
  await page.evaluate(() => { window.clip = makeMath('a'); updateMath(clip, 'b'); });
  const terminal = page.waitForEvent('console', {predicate: msg => msg.text().includes('MathJax initialization failed')});
  await page.clock.fastForward(31000);
  await terminal;
  assert.equal(attempts, 1);
  await page.evaluate(() => updateMath(clip, 'b'));
  await page.waitForSelector('mjx-container');
  assert.equal(attempts, 2);
  assert.equal(await page.locator('#MathJax-script').evaluate(tag => tag.nonce), 'host');
});

// Start the host script with the document already loaded but before the Flow
// runtime installs its resource listeners. Count executions, not HTTP requests:
// a browser can coalesce fetches and still evaluate the same bundle twice.
for (const elapsed of [20000, 31000]) {
  test(`a host load predating Flow executes exactly once after ${elapsed}ms`, async t => {
    const page = await openPage(t);
    const errors = [];
    page.on('pageerror', error => errors.push(error.message));
    await page.route(origin + '/', route => route.fulfill({contentType: 'text/html', headers: {'Content-Security-Policy': "script-src 'nonce-local-test'"}, body: '<!doctype html><body>'}));
    await page.goto(origin);
    await page.clock.install();
    let release;
    const gate = new Promise(resolve => { release = resolve; });
    const bundle = Buffer.concat([Buffer.from('window.hostExecutions++;\n'), math]);
    await page.route('**/host-math.js', async route => { await gate; await route.fulfill({contentType: 'application/javascript', body: bundle}); });
    await page.evaluate(() => {
      window.hostExecutions = 0;
      const tag = document.createElement('script');
      tag.id = 'MathJax-script'; tag.nonce = 'local-test'; tag.src = '/host-math.js'; document.head.appendChild(tag);
      window.originalHost = tag;
    });
    await page.evaluate(() => new Promise(resolve => {
      const tag = document.createElement('script'); tag.nonce = 'local-test'; tag.src = '/page.js';
      tag.onload = resolve; document.head.appendChild(tag);
    }));
    await page.evaluate(() => {
      window.clip = makeMath('a'); updateMath(clip, 'b'); makeMath('c');
      window.gone = makeMath('gone'); gone.destroyed = true;
    });
    await page.clock.fastForward(elapsed);
    release();
    await page.waitForFunction(() => clip.nativeWidget.querySelector('mjx-c.mjx-c1D44F') && document.querySelectorAll('mjx-container').length === 2);
    assert.equal(await page.evaluate(() => hostExecutions), 1);
    assert.equal(await page.evaluate(() => document.getElementById('MathJax-script') === originalHost), true);
    assert.equal(await page.evaluate(() => gone.nativeWidget.childElementCount), 0);
    assert.deepEqual(errors, []);
  });
}

test('a host can explicitly replace an ambiguous pre-runtime tag and wake pending clips', async t => {
  const page = await openPage(t);
  await page.route(origin + '/', route => route.fulfill({contentType: 'text/html', body: '<!doctype html><body>'}));
  await page.route('**/unavailable.js', route => route.abort());
  await page.goto(origin);
  await page.clock.install();
  await page.evaluate(() => new Promise(resolve => {
    const tag = document.createElement('script');
    tag.id = 'MathJax-script'; tag.src = '/unavailable.js'; tag.onerror = resolve; document.head.appendChild(tag);
  }));
  await page.addScriptTag({url: origin + '/page.js'});
  await page.evaluate(() => { window.clip = makeMath('a'); updateMath(clip, 'b'); });
  const notice = page.waitForEvent('console', {predicate: msg => msg.text().includes('Still waiting for the host MathJax-script')});
  await page.clock.fastForward(31000);
  await notice;
  await page.evaluate(() => {
    const tag = document.createElement('script'); tag.id = 'MathJax-script'; tag.src = '/host-math.js';
    document.getElementById(tag.id).replaceWith(tag);
  });
  await page.waitForFunction(() => clip.nativeWidget.querySelector('mjx-c.mjx-c1D44F'));
  assert.equal(await page.locator('mjx-container').count(), 1);
});

async function checkHostFallback(t, editTiming) {
  const page = await openPage(t);
  const errors = [];
  page.on('pageerror', error => errors.push(error.message));
  await page.route(origin + '/', route => route.fulfill({contentType: 'text/html', headers: {'Content-Security-Policy': "script-src 'nonce-local-test'"}, body: '<!doctype html><body>'}));
  let captureOriginal, captureFallback, originalRequests = 0, fallbackRequests = 0;
  const original = new Promise(resolve => { captureOriginal = resolve; });
  const fallback = new Promise(resolve => { captureFallback = resolve; });
  await page.route('**/unavailable.js', route => ++originalRequests === 1 ? captureOriginal(route) : route.abort());
  await page.route('**/fallback.js', route => { fallbackRequests++; captureFallback(route); });
  await page.goto(origin);
  await page.clock.install();
  await page.evaluate(immediate => new Promise(resolve => {
    window.hostExecutions = 0;
    const script = document.createElement('script');
    script.id = 'MathJax-script'; script.nonce = 'local-test'; script.src = '/unavailable.js';
    window.installFallback = () => {
      const next = document.createElement('script');
      next.id = script.id; next.nonce = script.nonce; next.src = '/fallback.js';
      script.replaceWith(next);
    };
    script.onerror = () => {
      window.originalFailed = true;
      if (immediate) installFallback(); else setTimeout(installFallback, 1500);
    };
    window.originalHost = script;
    document.head.appendChild(script);
    const runtime = document.createElement('script'); runtime.nonce = script.nonce; runtime.src = '/page.js';
    runtime.onload = resolve; document.head.appendChild(runtime);
  }), editTiming === 'immediate');
  await page.evaluate(lateViewer => {
    window.createViewers = () => {
      window.clip = makeMath('a'); updateMath(clip, 'b'); makeMath('c');
      window.gone = makeMath('gone'); gone.destroyed = true;
    };
    if (!lateViewer) createViewers();
  }, editTiming === 'late-viewer');
  await (await original).abort();
  if (editTiming !== 'immediate') {
    await page.waitForFunction(() => window.originalFailed);
    await page.clock.runFor(100);
    if (editTiming === 'late-viewer') await page.evaluate(() => createViewers());
    if (editTiming === 'before' || editTiming === 'late-viewer') {
      await page.evaluate(() => { updateMath(clip, 'c'); updateMath(clip, 'd'); });
      assert.equal(await page.evaluate(() => document.getElementById('MathJax-script') === originalHost), true);
    }
    await page.clock.fastForward(1500);
  }
  const replacement = await fallback;
  assert.equal(await page.locator('#MathJax-script').getAttribute('src'), '/fallback.js');
  if (editTiming === 'after') await page.evaluate(() => { updateMath(clip, 'c'); updateMath(clip, 'd'); });
  await replacement.fulfill({contentType: 'application/javascript', body: Buffer.concat([Buffer.from('window.hostExecutions++;\n'), math])});
  const lastGlyph = editTiming === 'immediate' ? 'mjx-c.mjx-c1D44F' : 'mjx-c.mjx-c1D451'; // italic b or d
  await page.waitForFunction(selector => clip.nativeWidget.querySelector(selector) && document.querySelectorAll('mjx-container').length === 2, lastGlyph);
  assert.equal(originalRequests, 1);
  assert.equal(fallbackRequests, 1);
  assert.equal(await page.evaluate(() => hostExecutions), 1);
  assert.equal(await page.evaluate(() => gone.nativeWidget.childElementCount), 0);
  assert.deepEqual(errors, []);
}

test('the host can install a fallback inside the original script error handler', t => checkHostFallback(t, 'immediate'));
test('formula edits before a scheduled host fallback preserve the original tag', t => checkHostFallback(t, 'before'));
test('formula edits after the host installs a fallback use its pending bundle', t => checkHostFallback(t, 'after'));
test('a first viewer arriving during host recovery waits for the scheduled fallback', t => checkHostFallback(t, 'late-viewer'));

test('a terminal host failure releases its listeners and the next clip update can retry', async t => {
  const page = await openPage(t);
  await page.goto(origin);
  await page.clock.install();
  let attempts = 0, capture;
  const pending = new Promise(resolve => { capture = resolve; });
  await page.route('**/host-math.js', route => ++attempts === 1 ? capture(route) : route.fulfill({contentType: 'application/javascript', body: math}));
  await page.evaluate(() => {
    // Count the temporary resource listeners installed for this attempt.
    const add = document.addEventListener.bind(document), remove = document.removeEventListener.bind(document);
    const watchers = {load: new Set(), error: new Set()};
    document.addEventListener = (type, fn, options) => { if (watchers[type]) watchers[type].add(fn); add(type, fn, options); };
    document.removeEventListener = (type, fn, options) => { if (watchers[type]) watchers[type].delete(fn); remove(type, fn, options); };
    window.watcherCount = () => watchers.load.size + watchers.error.size;
    const script = document.createElement('script'); script.id = 'MathJax-script'; script.src = '/host-math.js';
    script.onerror = () => { window.resourceFailed = true; };
    document.head.appendChild(script);
    window.clip = makeMath('a');
    document.addEventListener = add;
  });
  await (await pending).abort();
  await page.waitForFunction(() => window.resourceFailed);
  await page.clock.runFor(10);
  const failure = page.waitForEvent('console', {predicate: msg => msg.text().includes('MathJax initialization failed')});
  await page.clock.fastForward(31000);
  await failure;
  assert.equal(await page.evaluate(() => watcherCount()), 0);
  await page.evaluate(() => updateMath(clip, 'b'));
  await page.waitForFunction(() => clip.nativeWidget.querySelector('mjx-c.mjx-c1D44F'));
  assert.equal(attempts, 2);
});

test('Flow retries its own failed script without leaving a second tag', async t => {
  const page = await openPage(t);
  await page.route(origin + '/', route => route.fulfill({contentType: 'text/html', body: '<!doctype html><body><script src="/page.js"></script>'}));
  const src = 'https://cdn.jsdelivr.net/npm/mathjax@3.2.2/es5/tex-chtml.js';
  let attempts = 0;
  await page.route(src, route => ++attempts === 1 ? route.abort() : route.fulfill({contentType: 'application/javascript', headers: {'Access-Control-Allow-Origin': '*'}, body: math}));
  await page.goto(origin);
  const failure = page.waitForEvent('console', {predicate: msg => msg.text().includes('MathJax initialization failed')});
  await page.evaluate(() => { window.clip = makeMath('a'); });
  await failure;
  assert.equal(await page.locator('#MathJax-script').count(), 0);
  await page.evaluate(() => { updateMath(clip, 'b'); updateMath(clip, 'd'); });
  await page.waitForFunction(() => clip.nativeWidget.querySelector('mjx-c.mjx-c1D451'));
  assert.equal(await page.locator('#MathJax-script').count(), 1);
  assert.equal(attempts, 2);
});

test('Firebase waits for this worker to activate, retries redundancy and loads the configured key for an existing app', async t => {
  const page = await openPage(t);
  await page.goto(origin);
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
  const failed = page.waitForEvent('console', { predicate: msg => msg.text().includes('Firebase initialization failed') });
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

for (const hostKey of [false, true]) {
  test(`preinitialized default app keeps host options and uses the ${hostKey ? 'host' : 'site'} VAPID key`, async t => {
    const page = await openPage(t);
    await page.goto(origin);
    await page.addScriptTag({ content: `const firebaseConfig = { projectId: 'host-project' }; ${hostKey ? "const vapidKey = 'host-key';" : ''}` });
    await page.evaluate(() => {
      window.firebase = { apps: [{name: '[DEFAULT]'}], initializeApp() { throw new Error('unexpected reinitialization'); },
        messaging: () => ({onMessage() {}, getToken: async options => options.vapidKey}) };
      const active = Object.assign(new EventTarget(), {state: 'activated'});
      navigator.serviceWorker.register = async () => ({active});
      window.readyCount = 0; initFirebase(() => readyCount++); initFirebase(() => readyCount++);
    });
    await page.waitForFunction(() => readyCount === 2);
    assert.equal(await page.evaluate(() => new Promise(getToken)), hostKey ? 'host-key' : 'configured-test-key');
    assert.equal(await page.evaluate(() => firebaseConfig.projectId), 'host-project');
    assert.equal(await page.evaluate(() => typeof vapidKey !== 'undefined'), hostKey);
  });
}
