// Manual test; requires Playwright and Chrome. From the repository root:
// bin/flowc1 server=0 lib/material/tests/test_mdatatable_dom_ids.flow html=table.html
// TABLE_HTML=table.html node --test tests/js/datatable_dom_ids.test.cjs
const { before, after, test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { chromium } = require('playwright');

let browser, html;
before(async () => {
    html = fs.readFileSync(process.env.TABLE_HTML, 'utf8');
    browser = await chromium.launch({ channel: 'chrome' });
});
after(async () => { if (browser) await browser.close(); });

for (const [scenario, unavailable, reserved] of [
    ['with UUIDs', false, 0], ['without UUIDs', true, 0], ['after another app reserved IDs', true, 6]
]) {
    test(`table and row styles stay independent ${scenario}`, async t => {
        const context = await browser.newContext({ serviceWorkers: 'block' });
        t.after(() => context.close());
        await context.addInitScript(({ unavailable, reserved }) => {
            // Model another app that allocated IDs but hasn't attached its elements yet.
            if (reserved) document[Symbol.for('flow9.dataTableDomId')] = reserved;
            let n = 0;
            // Even insecure pages normally have getRandomValues. Force both sources to fail.
            const fail = () => { throw new Error('Random source unavailable'); };
            Object.defineProperty(crypto, 'randomUUID', { value: unavailable ? fail :
                () => '00000000-0000-4000-8000-' + String(++n).padStart(12, '0') });
            if (unavailable) Object.defineProperty(crypto, 'getRandomValues', { value: fail });
        }, { unavailable, reserved });
        // The host page already uses the next fallback ID.
        const hostId = `table-flow-datatable_${reserved + 1}`;
        const documentHtml = html.replace('<body>', `<body><div hidden id="${hostId}"></div>`);
        await context.route('**/*', route => route.request().isNavigationRequest()
            ? route.fulfill({ contentType: 'text/html', body: documentHtml }) : route.abort());
        const page = await context.newPage();
        await page.goto('https://table.invalid/?renderer=html&accessenabled=1');
        const tables = page.locator('table[id^="table-"]');
        await tables.nth(1).locator('tr[id^="row-"]').nth(1).waitFor({ state: 'attached' });
        const ids = [], selectedColors = [];
        assert.equal(await tables.count(), 2);
        for (const table of await tables.all()) {
            ids.push(await table.getAttribute('id'));
            const rows = table.locator('tr[id^="row-"]');
            assert.equal(await rows.count(), 2);
            for (const row of await rows.all()) ids.push(await row.getAttribute('id'));
            assert.deepEqual(await rows.evaluateAll(rs => rs.map(r => getComputedStyle(r).pointerEvents)), ['auto', 'none']);
            selectedColors.push(await rows.nth(0).evaluate(r => getComputedStyle(r).backgroundColor));
        }
        assert.equal(new Set(ids).size, ids.length);
        assert.equal(await page.locator('#' + hostId).count(), 1);
        assert.notEqual(selectedColors[0], selectedColors[1]);
        const counter = await page.evaluate(() => document[Symbol.for('flow9.dataTableDomId')]);
        if (unavailable) {
            assert.equal(counter, reserved + 1 + ids.length);
            for (const id of ids) assert.ok(Number(id.split('_')[1]) > reserved);
        } else {
            assert.equal(counter, undefined);
            for (const id of ids) assert.match(id, /^(table|row)-00000000-0000-4000-8000-\d{12}$/);
        }
    });
}
