// With Haxe, Playwright and Chrome: node --test tests/js/notification_badges/browser.test.js
const { before, after, test } = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { chromium } = require('playwright');

const root = path.resolve(__dirname, '../../..');
const helper = fs.readFileSync(path.join(root, 'www/js/db-helper.js'), 'utf8');
const messagingWorker = fs.readFileSync(path.join(root, 'www/js/firebase/firebase-messaging-sw.js'), 'utf8');
let browser, scratch, client;
before(async () => {
  scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'badge-test-'));
  const js = path.join(scratch, 'page.js');
  execFileSync('haxe', ['-cp', 'platforms/js', '-cp', 'platforms/common/haxe', '-cp', __dirname, '-main', 'BadgePage', '-js', js],
    { cwd: root, stdio: 'pipe' });
  client = fs.readFileSync(js, 'utf8');
  browser = await chromium.launch({ channel: 'chrome' });
});
after(async () => {
  if (browser) await browser.close();
  if (scratch) fs.rmSync(scratch, { recursive: true, force: true });
});

// Exercise the actual worker push and background listeners in a browser Worker
// with real shared IndexedDB. Only Firebase delivery and the push event are simulated.
const workerFixture = `
  self.importScripts = () => {};
  const firebaseConfig = {};
  let onBackground;
  const firebase = {initializeApp() {}, messaging: () => ({onBackgroundMessage(f) { onBackground = f; }})};
  ${helper}
  ${messagingWorker}
  self.onmessage = async ({data}) => {
    await openBadgeDB();
    const waits = [];
    for (const payload of data.messages) {
      const event = new Event('push');
      event.data = {json: () => payload};
      event.waitUntil = p => waits.push(p);
      dispatchEvent(event);
      if (data.background) waits.push(onBackground(payload));
    }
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
  function push(messages, background) {
    return first.evaluate(data => new Promise((resolve, reject) => {
      pushWorker.onmessage = event => resolve(event.data);
      pushWorker.onerror = event => reject(new Error(event.message));
      pushWorker.postMessage(data);
    }), { messages, background });
  }
  return { first, tab, push };
}

function message(id) { return { messageId: id, from: 'demo', data: { badge: 'inc', label: 'new' } }; }

test('two overlapping background pushes each increment the count', async t => {
  const { push } = await setup(t);
  assert.equal(await push([message('a'), message('b')], true), 12);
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
