// With Haxe, Playwright and Chrome: node --test tests/js/notification_badges/browser.test.js
const { before, after, test } = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const http = require('node:http');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { chromium } = require('playwright');

const root = path.resolve(__dirname, '../../..');
const helper = fs.readFileSync(path.join(root, 'www/js/db-helper.js'), 'utf8');
const messagingWorker = fs.readFileSync(path.join(root, 'www/js/firebase/firebase-messaging-sw.js'), 'utf8');
let browser, scratch, client, localOnly;
before(async () => {
  scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'badge-test-'));
  const js = path.join(scratch, 'page.js');
  execFileSync('haxe', ['-cp', 'platforms/js', '-cp', 'platforms/common/haxe', '-cp', __dirname, '-main', 'BadgePage', '-js', js],
    { cwd: root, stdio: 'pipe' });
  client = fs.readFileSync(js, 'utf8');
  execFileSync('haxe', ['-cp', 'platforms/js', '-cp', 'platforms/common/haxe', '-cp', __dirname, '-main', 'LocalPermissionPage', '-js', js],
    { cwd: root, stdio: 'pipe' });
  localOnly = fs.readFileSync(js, 'utf8');
  browser = await chromium.launch({ channel: 'chrome' });
});
after(async () => {
  if (browser) await browser.close();
  if (scratch) fs.rmSync(scratch, { recursive: true, force: true });
});

test('a sandboxed local-only notification app reaches main without service-worker access', async t => {
  const page = await browser.newPage(); t.after(() => page.close());
  await page.route('https://embedded.invalid/**', route => {
    const url = new URL(route.request().url());
    if (url.pathname === '/local.js') return route.fulfill({contentType: 'application/javascript', body: localOnly});
    return route.fulfill({contentType: 'text/html', body: url.pathname === '/local.html' ? '<script src="/local.js"></script>' :
      '<script>onmessage = e => window.permission = e.data</script><iframe sandbox="allow-scripts" src="/local.html"></iframe>'});
  });
  await page.goto('https://embedded.invalid/');
  const frame = page.frames().find(f => f.url().endsWith('/local.html'));
  assert.equal(await frame.evaluate(() => { try { void navigator.serviceWorker; } catch (e) { return e.name; } }), 'SecurityError');
  await page.waitForFunction(() => window.permission?.kind === 'local-permission');
  assert.equal(await page.evaluate(() => typeof permission.granted), 'boolean');
  // Explicit messaging setup in the same restricted environment also fails without throwing.
  await frame.addScriptTag({content: client});
  await frame.evaluate(() => startMessaging(() => { throw new Error('unavailable Firebase reported ready'); }));
});

// Model Firebase's two exclusive paths: foreground onMessage in each window,
// or an awaited onBackgroundMessage in the worker. No SDK downloads or sends.
const workerSdk = `
  const load = self.importScripts.bind(self);
  self.importScripts = url => { if (!url.startsWith('https:')) load(url); };
  let background;
  const firebase = {initializeApp() {}, messaging: () => ({onBackgroundMessage(fn) { background = fn; }})};
  self.addEventListener('push', event => {
    const {foreground, payload} = event.data.json();
    event.waitUntil((async () => {
      if (foreground) {
        for (const client of await clients.matchAll({type: 'window', includeUncontrolled: true})) {
          client.postMessage({fixtureForeground: payload});
        }
      } else {
        const forwarding = background(payload);
        if (!forwarding?.then) throw Error('Forwarding must extend the push lifetime');
        await forwarding;
      }
    })());
  });
  self.badges = [];
  Object.defineProperty(navigator, 'setAppBadge', {value: async n => badges.push(n)});
  self.push = (payload, foreground) => {
    const waits = [], event = new Event('push');
    event.data = {json: () => ({...payload, foreground, payload})};
    event.waitUntil = p => waits.push(p);
    dispatchEvent(event);
    if (payload.data?.badge != null && waits.length !== 2) throw Error('Missing badge waitUntil');
    return Promise.all(waits);
  };`;

async function site(t, initialUrl = '/', route) {
  const assets = {
    'js/firebase/firebase-messaging-sw.js': workerSdk + messagingWorker,
    'js/firebase/firebase-config.js': 'const firebaseConfig = {}; const vapidKey = "";',
    'js/db-helper.js': helper
  };
  const server = http.createServer((req, res) => {
    const asset = Object.keys(assets).find(name => req.url.endsWith('/' + name));
    res.writeHead(200, {'Content-Type': asset ? 'application/javascript' : 'text/html', 'Cache-Control': 'no-store'});
    res.end(asset ? assets[asset] : '<!doctype html>');
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const origin = `http://127.0.0.1:${server.address().port}`;
  const context = await browser.newContext();
  context.setDefaultTimeout(5000);
  t.after(async () => { await context.close(); await new Promise(resolve => server.close(resolve)); });
  // Install the recording SDK before page startup; a mock response cannot pass the release integrity check.
  await context.route('https://www.gstatic.com/**', route => route.abort());
  await context.addInitScript(`window.firebase = {apps: [], initializeApp() {}, messaging: () => ({onMessage(fn) {
      navigator.serviceWorker.addEventListener('message', e => { if (e.data.fixtureForeground) fn(e.data.fixtureForeground); });
    }})};`);
  async function open(url = '/', replacement) {
    const page = await context.newPage();
    await page.goto(origin + url);
    if (replacement) await page.evaluate(path => history.replaceState({}, '', path), replacement);
    await page.addScriptTag({content: client});
    await page.evaluate(() => {
      window.messages = []; window.raw = []; window.errors = []; window.ready = 0;
      navigator.serviceWorker.addEventListener('message', ({data}) => {
        if (data.action === 'flow_background_notification') raw.push(data.payload.messageId);
      });
      listen((id, title, body, from, stamp, fields) => messages.push({id, title, body, from, data: Object.fromEntries(fields)}));
      window.subscribe = (delay = 10) => subscribeBackground(delay, () => ready++, e => errors.push(e));
      startMessaging(() => { window.started = true; });
    });
    await page.waitForFunction(() => window.started);
    await page.evaluate(async () => { window.registration = await navigator.serviceWorker.getRegistration('js/firebase/'); });
    await page.waitForFunction(() => registration.active?.state === 'activated');
    return page;
  }
  const first = await open(initialUrl, route);
  const worker = context.serviceWorkers()[0];
  await first.addScriptTag({url: origin + '/js/db-helper.js'});
  await first.evaluate(() => setBadgeCount(10));
  return {origin, first, open, worker};
}

test('overlapping background increments commit separately even with repeated or absent IDs', async t => {
  const {worker} = await site(t);
  assert.deepEqual(await worker.evaluate(async () => {
    const inc = messageId => push({messageId, data: {badge: 'inc'}});
    await Promise.all([inc('same'), inc('same')]);
    await Promise.all([inc(), inc()]);
    return [badges, await getBadgeCount()];
  }), [[11, 12, 13, 14], 14]);
});

test('cold absolute updates stay in order and reject malformed badges', async t => {
  const {worker} = await site(t);
  assert.deepEqual(await worker.evaluate(async () => {
    const set = badge => push({data: {badge}}, true);
    const first = set('1'), second = set('2');
    await first;
    await Promise.all([second, set('3')]);
    for (const value of ['3.5', '1x', '2147483648', '-1', '+2147483647', 'inc', '0']) await set(value);
    return badges;
  }), [1, 2, 3, 0, 2147483647, 2147483647, 0]);
});

test('a failed database open leaves delivery intact and the next push retries', async t => {
  const {first, worker} = await site(t);
  await first.evaluate(() => { subscribe(); });
  await worker.evaluate(async () => {
    const open = indexedDB.open.bind(indexedDB);
    indexedDB.open = () => { throw Error('fixture open failure'); };
    await push({messageId: 'first', data: {badge: 'inc'}});
    indexedDB.open = open;
    await push({messageId: 'second', data: {badge: 'inc'}});
  });
  await first.waitForFunction(() => messages.length === 2);
  assert.deepEqual(await first.evaluate(async () => [messages.map(m => m.id), await getBadgeCount()]), [['first', 'second'], 11]);
});

test('both tabs get foreground and background callbacks, with one badge update per push', async t => {
  const {first, open, worker} = await site(t);
  const second = await open('/index.html?test#tab');
  for (const page of [first, second]) await page.evaluate(() => { subscribe(); });
  const data = {badge: 'inc', title: 'fallback', body: 'text', label: 'custom'};
  await worker.evaluate(async data => {
    await push({messageId: 'new', message_id: 'old', from: 'sender', notification: {title: 'title'}, data}, true);
    await push({message_id: 'legacy', data});
  }, data);
  for (const page of [first, second]) {
    await page.waitForFunction(() => messages.length === 2);
    assert.deepEqual(await page.evaluate(() => messages), [
      {id: 'new', from: 'sender', title: 'title', body: 'text', data},
      {id: 'legacy', from: undefined, title: 'fallback', body: 'text', data}
    ]);
  }
  assert.equal(await second.evaluate(() => typeof incrementBadgeCount), 'undefined');
  assert.deepEqual(await worker.evaluate(() => badges), [11, 12]);
  assert.equal(await first.evaluate(() => getBadgeCount()), 12);
});

test('background posts stay in the app directory; only subscribed pages call listeners', async t => {
  const {first, open, worker} = await site(t);
  const passive = await open(), other = await open('/other/');
  for (const page of [first, other]) await page.evaluate(() => { subscribe(); });
  await worker.evaluate(() => push({messageId: 'root'}));
  const sibling = first.context().serviceWorkers().find(w => w.url().includes('/other/'));
  await sibling.evaluate(() => push({messageId: 'other'}));
  await passive.waitForFunction(() => raw.length === 1);
  for (const page of [first, other]) await page.waitForFunction(() => messages.length === 1);
  for (const [page, id] of [[first, 'root'], [passive, 'root'], [other, 'other']]) {
    assert.deepEqual(await page.evaluate(() => [raw, messages.map(m => m.id)]), [[id], page === passive ? [] : [id]]);
  }
});

for (const [from, to] of [['/deep/link', '/index.html'], ['/index.html', '/deep/link']]) {
  test(`routing ${from} to ${to} before initialization rejects an unreachable subscription`, async t => {
    const {first, worker} = await site(t, from, to);
    await first.evaluate(() => { subscribe(); });
    await worker.evaluate(async () => {
      await push({messageId: 'background', data: {badge: 'inc'}});
      await push({messageId: 'foreground', data: {badge: 'inc'}}, true);
    });
    await first.waitForFunction(() => messages.length === 1);
    assert.match(await first.evaluate(() => errors[0]), /app directory/);
    assert.deepEqual(await first.evaluate(async () => [ready, raw, messages[0].id, await getBadgeCount()]),
      [0, [], 'foreground', 12]);
  });
}

test('same-directory routing and later History changes preserve delivery', async t => {
  const {first, worker} = await site(t, '/index.html?old#one', '/home?new#two');
  await first.evaluate(() => {
    history.pushState({}, '', '/deep/link');
    window.dispose = subscribe();
  });
  await worker.evaluate(() => push({messageId: 'first'}));
  await first.waitForFunction(() => messages.length === 1);
  await first.evaluate(() => history.replaceState({}, '', '/another/route'));
  await worker.evaluate(() => push({messageId: 'second'}));
  await first.waitForFunction(() => messages.length === 2);
  assert.deepEqual(await first.evaluate(() => {
    dispose();
    return [ready, errors, messages.map(m => m.id)];
  }), [1, [], ['first', 'second']]);
});

test('same-origin srcdoc can initialize messaging but cannot subscribe to background delivery', async t => {
  const {first, worker} = await site(t);
  const loaded = first.waitForEvent('framenavigated', frame => frame.url() === 'about:srcdoc');
  await first.evaluate(() => {
    const frame = document.createElement('iframe');
    frame.srcdoc = '<!doctype html><body></body>';
    document.body.append(frame);
  });
  const frame = await loaded;
  await frame.addScriptTag({content: client});
  await frame.evaluate(() => {
    window.events = [];
    listen(id => events.push(id));
    startMessaging(() => {
      const dispose = subscribeBackground(10, () => events.push('ok'), () => events.push('error'));
      dispose(); dispose();
      events.push('continued');
    });
  });
  await frame.waitForFunction(() => events.includes('continued'));
  await worker.evaluate(() => push({messageId: 'foreground'}, true));
  await frame.waitForFunction(() => events.includes('foreground'));
  assert.deepEqual(await frame.evaluate(() => events), ['error', 'continued', 'foreground']);
});

test('unavailable navigation timing rejects only the new subscription', async t => {
  const {first, worker} = await site(t);
  await first.evaluate(() => {
    window.dispose = subscribe();
    for (const lookup of [undefined, () => [], () => { throw Error('unavailable'); }]) {
      performance.getEntriesByType = lookup;
      const cancel = subscribe();
      cancel(); cancel();
    }
    delete performance.getEntriesByType;
  });
  await worker.evaluate(() => push({messageId: 'original'}));
  await first.waitForFunction(() => messages.length === 1);
  assert.deepEqual(await first.evaluate(() => {
    dispose();
    return [ready, errors.length, messages[0].id];
  }), [1, 3, 'original']);
});

test('handles share delayed delivery; final disposal cancels pending callbacks before resubscription', async t => {
  const {first, worker} = await site(t);
  await first.evaluate(() => {
    window.pending = new Map();
    const schedule = window.setTimeout, cancel = window.clearTimeout;
    window.setTimeout = (fn, ms, ...args) => {
      if (ms !== 400) return schedule(fn, ms, ...args);
      const key = Symbol(); pending.set(key, fn); return key;
    };
    window.clearTimeout = key => { if (!pending.delete(key)) cancel(key); };
    window.dispose = subscribe(400);
    subscribe(400)(); // Cancel before onOK.
    subscribe(100)(); // A conflicting delay must not change delivery.
  });
  await worker.evaluate(() => push({messageId: 'held'}));
  await first.waitForFunction(() => pending.size === 1);
  await first.evaluate(() => {
    window.next = subscribe(400); dispose(); dispose();
    for (const fire of pending.values()) fire();
    pending.clear();
  });
  await worker.evaluate(() => push({messageId: 'cancelled'}));
  await first.waitForFunction(() => pending.size === 1);
  assert.equal(await first.evaluate(() => { next(); next(); subscribe(0); return pending.size; }), 0);
  await worker.evaluate(() => push({messageId: 'fresh'}));
  await first.waitForFunction(() => messages.length === 2);
  assert.deepEqual(await first.evaluate(() => [ready, errors.length, messages.map(m => m.id)]), [3, 1, ['held', 'fresh']]);
});

test('browser-local push wakes the stopped worker without resubscription or stored subscriber records', async t => {
  const {origin, first} = await site(t);
  await first.evaluate(() => { window.dispose = subscribe(); });
  const cdp = await first.context().newCDPSession(first);
  function versionEvent(predicate) {
    return new Promise(resolve => {
      function updated({versions}) {
        const version = versions.find(predicate);
        if (version) { cdp.off('ServiceWorker.workerVersionUpdated', updated); resolve(version); }
      }
      cdp.on('ServiceWorker.workerVersionUpdated', updated);
    });
  }
  const activated = versionEvent(v => v.status === 'activated');
  await cdp.send('ServiceWorker.enable');
  const {versionId, registrationId} = await activated;
  const stopped = versionEvent(v => v.versionId === versionId && v.runningStatus === 'stopped');
  await cdp.send('ServiceWorker.stopWorker', {versionId});
  await stopped;
  const send = messageId => {
    const payload = {messageId, data: {badge: 'inc'}};
    return cdp.send('ServiceWorker.deliverPushMessage', {origin, registrationId, data: JSON.stringify({...payload, payload})});
  };
  await send('wake');
  await first.waitForFunction(() => messages.length === 1);
  await first.evaluate(() => { dispose(); dispose(); });
  await send('disposed');
  await first.waitForFunction(async () => raw.length === 2 && await getBadgeCount() === 12);
  assert.deepEqual(await first.evaluate(async () => {
    const db = await openBadgeDB();
    const keys = db.transaction('badge').objectStore('badge').getAllKeys();
    return new Promise(resolve => { keys.onsuccess = () => resolve([keys.result, messages.map(m => m.id), errors]); });
  }), [['count'], ['wake'], []]);
});
