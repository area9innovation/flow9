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
let browser, scratch, client, legacyClient, legacyWorker, legacyHelper;
before(async () => {
  scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'badge-test-'));
  const js = path.join(scratch, 'page.js');
  execFileSync('haxe', ['-cp', 'platforms/js', '-cp', 'platforms/common/haxe', '-cp', __dirname, '-main', 'BadgePage', '-js', js],
    { cwd: root, stdio: 'pipe' });
  client = fs.readFileSync(js, 'utf8');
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
  const firebase = { initializeApp() {}, messaging: () => ({onBackgroundMessage() {}}) };
  self.addEventListener('message', event => {
    if (event.data.action !== 'fixture-delivery') return;
    const payload = { fcmMessageId: 'fixture', message_id: 'fixture', data: {badge: 'inc'} };
    const push = new Event('push');
    const waits = [];
    push.data = {json: () => payload}; push.waitUntil = p => waits.push(p); dispatchEvent(push);
    event.waitUntil(Promise.all(waits).then(async () => {
      for (const c of await clients.matchAll({type:'window', includeUncontrolled:true})) {
        c.postMessage({...payload, isFirebaseMessaging: true, messageType: 'push-received'});
      }
    }));
  });`;

for (const mode of ['old page, updated standard worker', 'new page, active released worker', 'two new pages, opted-in worker']) {
  test(mode + ': each listener receives one notification and the badge changes from 10 to 11', async t => {
    const oldPage = mode.startsWith('old page');
    const oldWorker = mode.includes('active released worker');
    const assets = {
      '/page.js': oldPage ? legacyClient : client,
      '/js/db-helper.js': (oldWorker ? legacyHelper : helper) + `\nif (typeof window !== 'undefined') {
        const increment = window.incrementBadgeCount;
        window.incrementBadgeCount = () => window.lastPageIncrement = increment();
      }`,
      '/js/firebase/firebase-config.js': `const firebaseConfig = {}; const useWorkerOwnedPushBadges = ${!oldPage};`,
      '/js/firebase/firebase-messaging-sw.js': localWorkerSdk + (oldWorker ? legacyWorker : messagingWorker),
      '/js/firebase/firebase-messaging-badge-sw.js': oldWorker
        ? `self.addEventListener('install', e => e.waitUntil(new Promise(() => {})));` + badgeEntry : badgeEntry
    };
    const server = http.createServer((req, res) => {
      if (req.url === '/') return res.writeHead(200, {'Content-Type':'text/html'}).end('<!doctype html><script src="/page.js"></script>');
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
    const first = await context.newPage();
    await first.goto(origin);
    if (oldWorker) {
      await first.evaluate(async () => { window.previous = await navigator.serviceWorker.register('js/firebase/firebase-messaging-sw.js'); });
      await first.waitForFunction(() => previous.active?.state === 'activated');
    }
    const pages = [first];
    if (!oldPage && !oldWorker) { const second = await context.newPage(); await second.goto(origin); pages.push(second); }
    for (const page of pages) {
      await page.evaluate(() => {
        window.messages = [];
        listen((id, title, body, from, stamp, fields) => messages.push(fields));
        startMessaging(() => { window.messagingReady = true; });
      });
      await page.waitForFunction(() => window.messagingReady);
    }
    await first.addScriptTag({ url: origin + '/js/db-helper.js' });
    await first.evaluate(async () => {
      await setBadgeCount(10);
      window.registration = await navigator.serviceWorker.getRegistration('/js/firebase/');
    });
    await first.waitForFunction(() => registration.active?.state === 'activated');
    if (oldWorker) assert.match(await first.evaluate(() => registration.installing.scriptURL), /firebase-messaging-badge-sw\.js$/);
    await first.evaluate(() => registration.active.postMessage({ action: 'fixture-delivery' }));
    for (const page of pages) {
      await page.waitForFunction(() => messages.length > 0);
      assert.deepEqual(await page.evaluate(() => messages), [[['badge', 'inc']]]);
    }
    if (oldPage || oldWorker) {
      await first.waitForFunction(() => !!window.lastPageIncrement);
      await first.evaluate(() => lastPageIncrement);
    } else {
      assert.equal(await pages[1].evaluate(() => typeof incrementBadgeCount), 'undefined');
    }
    assert.equal(await first.evaluate(() => getBadgeCount()), 11);
  });
}
