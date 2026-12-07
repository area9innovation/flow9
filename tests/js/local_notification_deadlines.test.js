// With Haxe and Node 18+: node --test tests/js/local_notification_deadlines.test.js
const { before, after, test } = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');

let scratch, script;
before(() => {
  scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'notification-deadlines-'));
  const output = path.join(scratch, 'notifications.js');
  // The timer and Notification implementation is shared by JS targets.
  // Exclude the unrelated Firebase web SDK and expose the native to the fixture.
  execFileSync('haxe', ['-cp', 'platforms/js', '-cp', 'platforms/common/haxe', '-D', 'flow_nodejs',
    '--macro', 'addMetadata("@:expose", "NotificationsSupport")', 'NotificationsSupport', '-js', output
  ], { cwd: path.resolve(__dirname, '../..'), stdio: 'pipe' });
  script = fs.readFileSync(output, 'utf8');
});
after(() => { if (scratch) fs.rmSync(scratch, { recursive: true, force: true }); });

function clock() {
  let now = 1000, nextId = 0;
  const timers = new Map(), notifications = [];
  const context = vm.createContext({
    Date: class extends Date { constructor() { super(now); } },
    setInterval(fn, delay) { timers.set(++nextId, { fn, delay }); return nextId; },
    clearInterval(id) { timers.delete(id); },
    Notification: class {
      constructor(title) { this.title = title; this.closed = false; notifications.push(this); }
      close() { this.closed = true; }
    }
  });
  vm.runInContext(script, context);
  const native = context.NotificationsSupport;
  return {
    timers, notifications,
    schedule(delay, title) { native.scheduleLocalNotification(now + delay, 7, '', title, '', false, false, ''); },
    cancel() { native.cancelLocalNotification(7); },
    fire(delay) {
      assert.equal(timers.size, 1);
      const timer = timers.values().next().value;
      assert.equal(timer.delay, delay);
      now += delay;
      timer.fn();
    }
  };
}

test('cancel a deadline after its first maximum-length wait', () => {
  const fixture = clock();
  fixture.schedule(2 ** 31, 'later');
  fixture.fire(2 ** 31 - 1);
  assert.equal(fixture.notifications.length, 0);
  assert.equal(fixture.timers.size, 1);
  assert.equal(fixture.timers.values().next().value.delay, 1);
  fixture.cancel();
  assert.equal(fixture.timers.size, 0);
  assert.equal(fixture.notifications.length, 0);
});

test('a delayed close for a replaced ID leaves the new notification cancellable', () => {
  const fixture = clock();
  fixture.schedule(0, 'first');
  fixture.fire(0);
  const first = fixture.notifications[0];
  first.onshow?.();
  fixture.schedule(0, 'replacement');
  assert.equal(first.closed, true);
  fixture.fire(0);
  const replacement = fixture.notifications[1];
  replacement.onshow?.();
  first.onclose();
  fixture.cancel();
  assert.equal(replacement.closed, true);
});
