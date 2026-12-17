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
const badgeEntry = fs.readFileSync(path.join(root, 'www/js/firebase/firebase-messaging-badge-sw.js'), 'utf8');
let browser, scratch, client, localOnly, legacyClient, legacyWorker, legacyHelper;
before(async () => {
  scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'badge-test-'));
  const js = path.join(scratch, 'page.js');
  execFileSync('haxe', ['-cp', 'platforms/js', '-cp', 'platforms/common/haxe', '-cp', __dirname, '-main', 'BadgePage', '-js', js],
    { cwd: root, stdio: 'pipe' });
  client = fs.readFileSync(js, 'utf8');
  execFileSync('haxe', ['-cp', 'platforms/js', '-cp', 'platforms/common/haxe', '-cp', __dirname, '-main', 'LocalPermissionPage', '-js', js],
    { cwd: root, stdio: 'pipe' });
  localOnly = fs.readFileSync(js, 'utf8');
  // Test the released contracts rather than a hand-written imitation of the old client.
  // In a shallow checkout, fetch this revision before running the mixed-version cases.
  const released = file => execFileSync('git', ['show', `48589a34a9092eae3a92ead939ea266eba4df69f:${file}`], { cwd: root, encoding: 'utf8' });
  legacyWorker = released('www/js/firebase/firebase-messaging-sw.js');
  legacyHelper = released('www/js/db-helper.js');
  fs.writeFileSync(path.join(scratch, 'NotificationsSupport.hx'), released('platforms/js/NotificationsSupport.hx'));
  execFileSync('haxe', ['-cp', 'platforms/common/haxe', '-cp', scratch, '-cp', __dirname, '-main', 'BadgePage', '-js', js],
    { cwd: root, stdio: 'pipe' });
  legacyClient = fs.readFileSync(js, 'utf8');
  browser = await chromium.launch({ channel: 'chrome' });
});
after(async () => {
  if (browser) await browser.close();
  if (scratch) fs.rmSync(scratch, { recursive: true, force: true });
});

// Exercise the actual worker push and background listeners in a browser Worker
// with real shared IndexedDB. Only Firebase delivery and the push event are simulated.
const workerFixture = `
  self.flowBadgeWorkerEntry = true;
  self.registration = {scope: 'https://badge.invalid/js/firebase/'};
  self.importScripts = () => {};
  const firebaseConfig = {};
  let onBackground;
  const firebase = {initializeApp() {}, messaging: () => ({onBackgroundMessage(f) { onBackground = f; }})};
  ${helper}
  ${messagingWorker}
  self.onmessage = async ({data}) => {
    function push(payload) {
      const waits = [];
      const event = new Event('push');
      event.data = {json: () => payload};
      event.waitUntil = p => waits.push(p);
      dispatchEvent(event);
      if (data.background) waits.push(onBackground(payload));
      return Promise.all(waits);
    }
    const waits = data.messages.map(push);
    if (data.afterFirst) waits.push(waits[0].then(() => push(data.afterFirst)));
    await Promise.all(waits);
    postMessage(await getBadgeCount());
  };`;

async function setup(t) {
  const context = await browser.newContext();
  t.after(() => context.close());
  await context.route('**/*', route => {
    if (route.request().url() === 'https://badge.invalid/') return route.fulfill({ contentType: 'text/html', body: '<!doctype html>' });
    if (route.request().url() === 'https://badge.invalid/js/db-helper.js') return route.fulfill({ contentType: 'text/javascript', body: helper });
    return route.abort();
  });
  async function tab() {
    const page = await context.newPage();
    await page.goto('https://badge.invalid/');
    await page.addScriptTag({ content: client });
    await page.evaluate(() => { window.deliveries = []; listen((id, title, body, from, stamp, fields) => deliveries.push({ id, fields })); });
    return page;
  }
  const first = await tab();
  await first.addScriptTag({ content: helper });
  await first.evaluate(async source => {
    window.pushWorker = new Worker(URL.createObjectURL(new Blob([source], { type: 'text/javascript' })));
    await setBadgeCount(10);
  }, workerFixture);
  function push(messages, background, afterFirst) {
    return first.evaluate(data => new Promise((resolve, reject) => {
      pushWorker.onmessage = event => resolve(event.data);
      pushWorker.onerror = event => reject(new Error(event.message));
      pushWorker.postMessage(data);
    }), { messages, background, afterFirst });
  }
  return { first, tab, push };
}

function message(id) { return { messageId: id, from: 'demo', data: { badge: 'inc', label: 'new' } }; }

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

test('two overlapping background pushes each increment the count', async t => {
  const { push } = await setup(t);
  assert.equal(await push([message('a'), message('b')], true), 12);
});

test('a third absolute update cannot overtake a pending update on a cold worker', async t => {
  const { push } = await setup(t);
  const absolute = n => ({ data: { badge: String(n) } });
  assert.equal(await push([absolute(1), absolute(2)], false, absolute(3)), 3);
});

test('a failed database open can be retried', async t => {
  const { first } = await setup(t);
  const page = await first.context().newPage();
  await page.goto('https://badge.invalid/');
  await page.addScriptTag({ content: helper });
  const count = await page.evaluate(async () => {
    const open = indexedDB.open.bind(indexedDB);
    indexedDB.open = () => { throw new Error('fixture open failure'); };
    try { await incrementBadgeCount(); throw new Error('unexpected success'); }
    catch (e) { if (e.message !== 'fixture open failure') throw e; }
    indexedDB.open = open;
    await incrementBadgeCount();
    return getBadgeCount();
  });
  assert.equal(count, 11);
});

test('one foreground push updates the badge once and delivers the message to both tabs', async t => {
  const { first, tab, push } = await setup(t);
  const second = await tab(); // Has not loaded the badge helper.
  const payload = message('shared-message');
  assert.equal(await push([payload], false), 11);
  for (const page of [first, second]) {
    const received = await page.evaluate(msg => { receiveFirebaseMessage(msg); return deliveries; }, payload);
    assert.deepEqual(received, [{ id: payload.messageId, fields: [['badge', 'inc'], ['label', 'new']] }]);
  }
  assert.equal(await first.evaluate(() => getBadgeCount()), 11);
});

test('distinct push events without message IDs are not collapsed', async t => {
  const { push } = await setup(t);
  const payload = { data: { badge: 'inc' } };
  assert.equal(await push([payload, payload], false), 12);
  assert.equal(await push([{ data: { badge: '3.5' } }], false), 12);
  assert.equal(await push([{ data: { badge: '0' } }], false), 0);
});

// Use real registrations so MessageEvent.source identifies the delivering worker,
// including when the page has requested another entry which is still installing.
const localWorkerSdk = `
  const loadLocal = self.importScripts.bind(self);
  self.importScripts = (...urls) => urls.filter(url => !url.startsWith('https://www.gstatic.com/')).forEach(url => loadLocal(url));
  let fixtureBackground;
  const firebase = { initializeApp() {}, messaging: () => ({onBackgroundMessage(cb) { fixtureBackground = cb; }}) };
  self.addEventListener('push', event => {
    const payload = event.data.json();
    if (payload.fixtureBrowserPush) event.waitUntil(Promise.resolve(fixtureBackground(payload)));
  });
  self.addEventListener('message', event => {
    if (event.data.action === 'subscribe_on_messages') event.source.postMessage({fixtureSubscribeRequest: true});
    if (event.data.action !== 'fixture-delivery' && event.data.action !== 'fixture-background') return;
    const payload = { fcmMessageId: 'fixture', message_id: 'fixture', data: {badge: 'inc'} };
    if (event.data.label) payload.data.label = event.data.label;
    const push = new Event('push');
    const waits = [];
    push.data = {json: () => payload}; push.waitUntil = p => waits.push(p); dispatchEvent(push);
    if (event.data.action === 'fixture-background') {
      waits.push(fixtureBackground(payload));
      event.waitUntil(Promise.all(waits).then(() => event.ports[0].postMessage('forwarded')));
      return;
    }
    event.waitUntil(Promise.all(waits).then(async () => {
      for (const c of await clients.matchAll({type:'window', includeUncontrolled:true})) {
        c.postMessage({...payload, isFirebaseMessaging: true, messageType: 'push-received'});
      }
    }));
  });`;

async function messagingSite(t, {oldPage = false, oldWorker = false, optedIn = false, holdBadgeInstall = false, holdDelay = 0} = {}) {
    // Give the test control over when the worker's forwarding callbacks run.
    const timerGate = `
      const held = [], schedule = self.setTimeout.bind(self);
      self.setTimeout = (fn, delay, ...args) => delay === ${holdDelay} ? held.push(() => fn(...args)) : schedule(fn, delay, ...args);
      self.addEventListener('message', e => {
        if (e.data.action === 'fixture-flush') {
          const timers = held.splice(0);
          for (const fire of timers) fire();
          e.ports[0].postMessage({flushed: timers.length});
        }
      });`;
    const assets = {
      '/page.js': oldPage ? legacyClient : client,
      '/js/db-helper.js': (oldWorker ? legacyHelper : helper) + `\nif (typeof window !== 'undefined') {
        const increment = window.incrementBadgeCount;
        window.incrementBadgeCount = () => window.lastPageIncrement = increment();
      }`,
      '/js/firebase/firebase-messaging-sw.js': (holdDelay ? timerGate : '') + localWorkerSdk + (oldWorker ? legacyWorker : messagingWorker),
      '/js/firebase/firebase-messaging-badge-sw.js': (holdBadgeInstall ? `
        let release; const gate = new Promise(resolve => { release = resolve; });
        self.addEventListener('install', e => e.waitUntil(gate));
        self.addEventListener('message', e => { if (e.data.action === 'release-install') release(); });` : '') + badgeEntry
    };
    const server = http.createServer((req, res) => {
      if (req.url === '/') return res.writeHead(200, {'Content-Type':'text/html'}).end('<!doctype html><script src="/page.js"></script>');
      if (req.url === '/js/firebase/firebase-config.js') return res.writeHead(200, {'Content-Type':'application/javascript', 'Cache-Control':'no-store'}).end(`const firebaseConfig = {}; const useWorkerOwnedPushBadges = ${optedIn};`);
      if (!Object.hasOwn(assets, req.url)) return res.writeHead(404).end();
      res.writeHead(200, {'Content-Type':'application/javascript', 'Cache-Control':'no-store'}).end(assets[req.url]);
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    const origin = `http://127.0.0.1:${server.address().port}`;
    const context = await browser.newContext();
    t.after(async () => { await context.close(); await new Promise(resolve => server.close(resolve)); });
    await context.route('https://www.gstatic.com/**', route => route.fulfill({ contentType: 'application/javascript',
      body: route.request().url().endsWith('firebase-app-compat.js') ? `window.firebase = {initializeApp() {}, messaging: () => ({
        onMessage(f) { navigator.serviceWorker.addEventListener('message', e => {
          if (e.data.isFirebaseMessaging) f({...e.data, messageId:e.data.fcmMessageId});
        }); }
      })};` : '' }));
    async function open() {
      const page = await context.newPage();
      await page.goto(origin);
      if (oldWorker) {
        await page.evaluate(async () => { window.previous = await navigator.serviceWorker.register('js/firebase/firebase-messaging-sw.js'); });
        await page.waitForFunction(() => previous.active?.state === 'activated');
      }
      await page.evaluate(() => {
        window.messages = []; window.errors = []; window.acks = 0;
        listen((id, title, body, from, stamp, fields) => messages.push(fields));
        window.subscribe = (delay = 10) => { window.disposeBackground = subscribeBackground(delay, () => acks++, e => errors.push(e)); };
        startMessaging(() => { window.messagingReady = true; });
      });
      await page.waitForFunction(() => window.messagingReady);
      await page.evaluate(async () => { window.registration = await navigator.serviceWorker.getRegistration('/js/firebase/'); });
      await page.waitForFunction(() => registration.active?.state === 'activated');
      return page;
    }
    return {open, origin, setOptedIn(value) { optedIn = value; }};
}

for (const mode of ['old page, updated standard worker', 'new page, active released worker', 'two new pages, standard worker', 'two new pages, opted-in worker']) {
  test(mode + ': foreground callbacks and badge ownership', async t => {
    const oldPage = mode.startsWith('old page');
    const oldWorker = mode.includes('active released worker');
    const optedIn = oldWorker || mode.includes('opted-in');
    const {open, origin} = await messagingSite(t, { oldPage, oldWorker, optedIn, holdBadgeInstall: oldWorker });
    const first = await open();
    const pages = oldPage || oldWorker ? [first] : [first, await open()];
    await first.addScriptTag({ url: origin + '/js/db-helper.js' });
    await first.evaluate(() => setBadgeCount(10));
    if (oldWorker) assert.match(await first.evaluate(() => registration.installing.scriptURL), /firebase-messaging-badge-sw\.js$/);
    await first.evaluate(() => registration.active.postMessage({ action: 'fixture-delivery' }));
    for (const page of pages) {
      await page.waitForFunction(() => messages.length > 0);
      assert.deepEqual(await page.evaluate(() => messages), [[['badge', 'inc']]]);
    }
    if (!optedIn || oldWorker) {
      for (const page of pages) {
        await page.waitForFunction(() => !!window.lastPageIncrement);
        await page.evaluate(() => lastPageIncrement);
      }
    } else {
      assert.equal(await pages[1].evaluate(() => typeof incrementBadgeCount), 'undefined');
    }
    assert.equal(await first.evaluate(() => getBadgeCount()), !optedIn ? 10 + pages.length : 11);
  });
}

async function background(page, label) {
  await page.evaluate(label => new Promise(resolve => {
    const channel = new MessageChannel(); channel.port1.onmessage = e => {
      if (e.data === 'forwarded') { channel.port1.close(); resolve(); }
    };
    registration.active.postMessage({ action: 'fixture-background', label }, [channel.port2]);
  }), label);
}

test('background subscriptions report replacement, then bind to the activated entry', async t => {
  const site = await messagingSite(t, {holdBadgeInstall: true});
  const previous = await site.open();
  await previous.evaluate(() => subscribe());
  await previous.waitForFunction(() => acks === 1);
  site.setOptedIn(true);
  const next = await site.open();
  await next.waitForFunction(() => registration.installing?.state === 'installing');
  await next.evaluate(() => subscribe());
  assert.match(await next.evaluate(() => errors[0]), /activate/);
  assert.equal(await next.evaluate(() => acks), 0);
  await background(previous);
  await previous.waitForFunction(() => messages.length === 1);
  await next.evaluate(() => registration.installing.postMessage({action: 'release-install'}));
  await next.waitForFunction(() => registration.active?.scriptURL.endsWith('/firebase-messaging-badge-sw.js') && registration.active.state === 'activated');
  await previous.waitForFunction(() => errors.length === 1);
  assert.match(await previous.evaluate(() => errors[0]), /replaced/);
  await previous.evaluate(() => { disposeBackground(); subscribe(); });
  assert.match(await previous.evaluate(() => errors[1]), /activate/);
  await next.evaluate(() => subscribe());
  await next.waitForFunction(() => acks === 1);
  await background(next);
  await next.waitForFunction(() => messages.length === 1);
  assert.equal(await previous.evaluate(() => messages.length), 1);
  await next.evaluate(() => { disposeBackground(); subscribe(); });
  await next.waitForFunction(() => acks === 2);
  const other = await site.open();
  await other.evaluate(() => subscribe());
  await other.waitForFunction(() => acks === 1);
  await background(next);
  await next.waitForFunction(() => messages.length === 2);
  await other.waitForFunction(() => messages.length === 1);
  await other.evaluate(() => disposeBackground());
  await background(next);
  await next.waitForFunction(() => messages.length === 3);
  assert.equal(await other.evaluate(() => messages.length), 1);
  await other.close();

  // Roll back with a fresh initialization. The standard entry is page-owned again.
  site.setOptedIn(false);
  const rollback = await site.open();
  await rollback.waitForFunction(() => registration.active?.scriptURL.endsWith('/firebase-messaging-sw.js') && registration.active.state === 'activated');
  await next.waitForFunction(() => errors.length === 2);
  await rollback.evaluate(() => subscribe());
  await rollback.waitForFunction(() => acks === 1);
  await background(rollback);
  await rollback.waitForFunction(() => messages.length === 1);
  await previous.close();
  await rollback.addScriptTag({url: site.origin + '/js/db-helper.js'});
  await rollback.evaluate(async () => { await setBadgeCount(10); registration.active.postMessage({action: 'fixture-delivery'}); });
  for (const page of [next, rollback]) {
    await page.waitForFunction(() => !!window.lastPageIncrement);
    await page.evaluate(() => lastPageIncrement);
  }
  assert.equal(await rollback.evaluate(() => getBadgeCount()), 12);
});

test('a released subscribed page also applies a background badge forwarded by the standard worker', async t => {
  const site = await messagingSite(t, {oldPage: true});
  const page = await site.open();
  await page.addScriptTag({url: site.origin + '/js/db-helper.js'});
  await page.evaluate(() => setBadgeCount(10));
  await page.evaluate(() => subscribe());
  await page.waitForFunction(() => acks === 1);
  await background(page);
  await page.waitForFunction(() => !!window.lastPageIncrement);
  await page.evaluate(() => lastPageIncrement);
  assert.equal(await page.evaluate(() => getBadgeCount()), 12);
});

// Stop the worker thread without changing its version or navigating the page.
// deliverPushMessage dispatches a browser-local push to this registration.
async function stoppedWorkerFixture(page, origin) {
  const cdp = await page.context().newCDPSession(page);
  const script = await page.evaluate(() => registration.active.scriptURL);
  function versionEvent(predicate) {
    return new Promise(resolve => {
      function updated({versions}) {
        const version = versions.find(v => v.scriptURL === script && predicate(v));
        if (version) { cdp.off('ServiceWorker.workerVersionUpdated', updated); resolve(version); }
      }
      cdp.on('ServiceWorker.workerVersionUpdated', updated);
    });
  }
  const activated = versionEvent(v => v.status === 'activated');
  await cdp.send('ServiceWorker.enable');
  const {versionId, registrationId} = await activated;
  return {
    async stop() {
      const stopped = versionEvent(v => v.versionId === versionId && v.runningStatus === 'stopped');
      await cdp.send('ServiceWorker.stopWorker', {versionId});
      await stopped;
    },
    push(label) {
      const data = JSON.stringify({fixtureBrowserPush: true, messageId: label, data: {badge: 'inc', label}});
      return cdp.send('ServiceWorker.deliverPushMessage', {origin, registrationId, data});
    }
  };
}

for (const oldWorker of [false, true]) {
  test(oldWorker ? 'resubscribing after idle repairs the released worker port' : 'a background subscription survives same-version idle stop/wake', async t => {
    const site = await messagingSite(t, {oldWorker, optedIn: !oldWorker});
    const page = await site.open();
    const browserWorker = await stoppedWorkerFixture(page, site.origin);
    await page.evaluate(() => {
      window.requests = 0;
      navigator.serviceWorker.addEventListener('message', e => { if (e.data.fixtureSubscribeRequest) requests++; });
      subscribe(); window.disposeFirst = disposeBackground;
    });
    await page.waitForFunction(() => acks === 1 && requests === 1);
    await browserWorker.push('before idle');
    await page.waitForFunction(() => messages.length === 1);
    await browserWorker.stop();
    if (!oldWorker) {
      // No subscribe call intervenes: the push wakes the worker and reaches the original listener.
      await browserWorker.push('wake');
      await page.waitForFunction(() => messages.length === 2);
    }
    await page.evaluate(() => subscribe());
    await page.waitForFunction(() => acks === 2 && requests === 2);
    await page.evaluate(() => disposeFirst());
    await browserWorker.push('after ACK');
    await page.waitForFunction(() => messages.some(fields => fields.some(pair => pair[1] === 'after ACK')));
    await page.evaluate(() => disposeBackground());
    await background(page);
    const labels = await page.evaluate(() => messages.map(fields => Object.fromEntries(fields).label));
    assert.deepEqual(labels, oldWorker ? ['before idle', 'after ACK'] : ['before idle', 'wake', 'after ACK']);
    assert.equal(await page.evaluate(() => errors.length), 0);
  });
}

function subscriptionRecords(page) {
  return page.evaluate(async () => {
    const db = await openBadgeDB();
    return new Promise((resolve, reject) => {
      const read = db.transaction('badge').objectStore('badge').getAll();
      read.onsuccess = () => resolve(read.result.filter(value => value && value.subscriptionId));
      read.onerror = () => reject(read.error);
    });
  });
}

test('worker ACK commits only subscription metadata and cleanup removes abandoned clients', async t => {
  const site = await messagingSite(t, {optedIn: true});
  const first = await site.open(), second = await site.open();
  await first.addScriptTag({url: site.origin + '/js/db-helper.js'});
  const records = () => subscriptionRecords(first);
  for (const page of [first, second]) {
    await page.evaluate(() => subscribe());
    await page.waitForFunction(() => acks === 1);
  }
  const enrolled = await records();
  assert.equal(enrolled.length, 2);
  for (const record of enrolled) assert.deepEqual(Object.keys(record).sort(), ['clientId', 'delay', 'subscriptionId']);
  await second.close(); // No disposer runs on this page.
  await background(first);
  assert.equal((await records()).length, 1);
  await first.evaluate(() => disposeBackground());
  await background(first);
  assert.deepEqual(await records(), []);
});

for (const persistent of [false, true]) {
  test(persistent ? 'unsubscribe reports failure after two aborted deletes' : 'unsubscribe retries an aborted delete and stays disposed across idle wake', async t => {
    const site = await messagingSite(t);
    const page = await site.open();
    const worker = await stoppedWorkerFixture(page, site.origin);
    await page.addScriptTag({url: site.origin + '/js/db-helper.js'});
    await page.evaluate(() => {
      window.replies = []; window.forwarded = [];
      navigator.serviceWorker.addEventListener('message', ({data}) => {
        if (data.action === 'unsubscribe_from_messages') replies.push(data.status);
        if (data.action === 'flow_background_notification') forwarded.push(data.payload.data.label);
      });
      subscribe();
    });
    await page.waitForFunction(() => acks === 1);
    const sw = page.context().serviceWorkers()[0];
    await sw.evaluate(persistent => {
      const remove = IDBObjectStore.prototype.delete;
      self.attempts = 0;
      IDBObjectStore.prototype.delete = function(key) {
        const request = remove.call(this, key);
        // A successful request is not a committed removal.
        if (++attempts === 1 || persistent) request.onsuccess = () => this.transaction.abort();
        return request;
      };
    }, persistent);
    await page.evaluate(() => { disposeBackground(); disposeBackground(); });
    await page.waitForFunction(() => replies.length > 0);
    assert.equal(await sw.evaluate(() => attempts), 2);
    assert.deepEqual(await page.evaluate(() => replies), [persistent ? 'Failed' : 'OK']);
    assert.equal((await subscriptionRecords(page)).length, persistent ? 1 : 0);
    await background(page, 'disposed');
    if (!persistent) {
      await worker.stop();
      await worker.push('wake');
      await page.waitForFunction(async () => await getBadgeCount() === 2);
      await background(page, 'after wake');
      assert.deepEqual(await subscriptionRecords(page), []);
      assert.deepEqual(await page.evaluate(() => forwarded), []);
    }
    assert.deepEqual(await page.evaluate(() => [messages, errors]), [[], []]);
  });
}

async function flushTimers(page, expected) {
  const count = await page.evaluate(() => new Promise(resolve => {
    const channel = new MessageChannel();
    channel.port1.onmessage = e => {
      if ('flushed' in e.data) { channel.port1.close(); resolve(e.data.flushed); }
    };
    registration.active.postMessage({action: 'fixture-flush'}, [channel.port2]);
  }));
  assert.equal(count, expected);
}

test('a shared forwarding timer rechecks each subscription after renewal or disposal', async t => {
  const site = await messagingSite(t, {holdDelay: 10});
  const first = await site.open(), second = await site.open();
  await first.addScriptTag({url: site.origin + '/js/db-helper.js'});
  await first.evaluate(() => setBadgeCount(0));
  for (const page of [first, second]) {
    await page.evaluate(() => {
      window.forwarded = [];
      navigator.serviceWorker.addEventListener('message', e => {
        if (e.data.action === 'flow_background_notification') forwarded.push(e.data.payload.data.label);
      });
      subscribe();
    });
    await page.waitForFunction(() => acks === 1);
  }
  const pending = background(first, 'pending');
  await first.waitForFunction(async () => await getBadgeCount() === 1);
  await first.evaluate(() => { const old = disposeBackground; subscribe(); old(); });
  await second.evaluate(() => { disposeBackground(); subscribe(); });
  for (const page of [first, second]) {
    await page.waitForFunction(() => acks === 2);
    assert.deepEqual(await page.evaluate(() => forwarded), []);
  }
  await flushTimers(first, 1);
  await pending;
  const next = background(first, 'next');
  await first.waitForFunction(async () => await getBadgeCount() === 2);
  await flushTimers(first, 1);
  await next;
  for (const page of [first, second]) {
    await page.waitForFunction(() => forwarded.includes('next'));
    const expected = page === first ? ['pending', 'next'] : ['next'];
    assert.deepEqual(await page.evaluate(() => forwarded), expected);
    assert.deepEqual(await page.evaluate(() => messages.map(fields => Object.fromEntries(fields).label)), expected);
  }
});

test('released worker renewals retain scheduled deliveries only for the active logical subscription', async t => {
  const site = await messagingSite(t, {oldWorker: true, holdDelay: 400});
  const page = await site.open();
  const cdp = await page.context().newCDPSession(page);
  await page.evaluate(() => {
    window.handles = []; window.requests = 0; window.passive = [];
    navigator.serviceWorker.addEventListener('message', e => { if (e.data.fixtureSubscribeRequest) requests++; });
    listen((id, title, body, from, stamp, fields) => passive.push(Object.fromEntries(fields).label));
  });
  async function enroll(expected) {
    await page.evaluate(() => { subscribe(400); handles.push(disposeBackground); });
    await page.waitForFunction(n => acks === n && requests === n, expected);
  }
  const flush = expected => flushTimers(page, expected);
  await enroll(1);
  await background(page, 'control'); await flush(1);
  await page.waitForFunction(() => messages.length === 1);
  await background(page, 'in-flight');
  await enroll(2);
  await page.evaluate(() => handles[0]()); // Another handle still owns this subscription.
  await cdp.send('HeapProfiler.collectGarbage');
  await flush(1);
  await page.waitForFunction(() => messages.length === 2);
  await background(page, 'after'); await flush(1);
  await page.waitForFunction(() => messages.length === 3);

  await background(page, 'cancel-retired');
  await enroll(3);
  await background(page, 'cancel-current');
  await page.evaluate(() => { handles[1](); handles[2](); handles[2](); });
  await enroll(4); // Late messages must not cross into a new logical subscription.
  await flush(2);
  await background(page, 'new-subscription'); await flush(1);
  await page.waitForFunction(() => passive.includes('new-subscription'));
  const expected = ['control', 'in-flight', 'after', 'new-subscription'];
  assert.deepEqual(await page.evaluate(() => messages.map(fields => Object.fromEntries(fields).label)), expected);
  assert.deepEqual(await page.evaluate(() => passive), expected);
  assert.deepEqual(await page.evaluate(() => [requests, acks, errors.length]), [4, 4, 0]);
});
