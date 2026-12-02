// With Playwright and Chrome available, compile tests/html2form_picture_svg_test.flow
// with html=picture.html, then run: PICTURE_HTML=picture.html node --test tests/js/svg_picture.test.js
const { before, after, test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { chromium } = require('playwright');

const pageOrigin = 'https://reader.invalid';
const imageOrigin = 'https://pictures.invalid';
const redPng = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC';
const svg = body => `<svg xmlns="http://www.w3.org/2000/svg" width="24" height="16">${body}</svg>`;
const rectangle = '<rect width="24" height="16" fill="red"/>';
const pictures = {
	'/legacy.svg': svg(`<image width="24" height="16" preserveAspectRatio="none" href="data:img/png;base64,${redPng}"/>`),
	'/converted.svg': svg('<foreignObject width="1" height="1"/>' + rectangle),
	'/plain.svg': svg(rectangle)
};

let browser;
let html;
before(async () => {
	html = fs.readFileSync(process.env.PICTURE_HTML);
	browser = await chromium.launch({ channel: 'chrome' });
});
after(async () => { if (browser) await browser.close(); });

async function openPicture(t, url, scale = 1) {
	const context = await browser.newContext({ deviceScaleFactor: scale, serviceWorkers: 'block' });
	t.after(() => context.close());
	await context.route('**/*', route => {
		const request = new URL(route.request().url());
		if (request.origin === pageOrigin && request.pathname === '/index.html') {
			return route.fulfill({ contentType: 'text/html', body: html });
		}
		if (request.href === url) {
			return route.fulfill({ contentType: 'image/svg+xml', headers: { 'access-control-allow-origin': pageOrigin }, body: pictures[request.pathname] });
		}
		return route.abort();
	});
	const page = await context.newPage();
	const params = new URLSearchParams({ renderer: 'html', accessenabled: '1', picture: url });
	await page.goto(`${pageOrigin}/index.html?${params}`);
	await page.waitForFunction(() => document.title === 'Picture loaded' || document.title === 'SVG picture test passed');
	return page;
}

for (const scale of [1, 2]) {
	test(`html2form decodes the legacy SVG at ${scale}x`, async t => {
		const page = await openPicture(t, '', scale);
		assert.equal(await page.title(), 'SVG picture test passed');
		const pixel = await page.locator('img.nativeWidget').evaluate(img => {
			const ctx = document.createElement('canvas').getContext('2d');
			ctx.drawImage(img, 0, 0);
			return [...ctx.getImageData(10, 8, 1, 1).data];
		});
		assert.deepEqual(pixel, [255, 0, 0, 255]);
	});
}

test('legacy picture retains its accessible name and referrer policy', async t => {
	const page = await openPicture(t, imageOrigin + '/legacy.svg');
	const image = page.locator('img.nativeWidget');
	assert.equal(await image.getAttribute('aria-label'), 'Figure 1');
	assert.equal(await image.getAttribute('referrerpolicy'), 'no-referrer');
});

for (const [url, expectedRed] of [[pageOrigin + '/converted.svg', 384], [imageOrigin + '/converted.svg', 384], [imageOrigin + '/plain.svg', 0]]) {
	test(`picture snapshot: ${url}`, async t => {
		const page = await openPicture(t, url);
		const redPixels = await page.evaluate(async () => {
			const image = new Image();
			image.src = await new Promise(resolve => RenderSupport.getClipSnapshot(RenderSupport.mainRenderClip(), resolve));
			await image.decode();
			const ctx = document.createElement('canvas').getContext('2d');
			ctx.drawImage(image, 0, 0);
			const { data } = ctx.getImageData(0, 0, 24, 16);
			let count = 0;
			for (let i = 0; i < data.length; i += 4) {
				if (data[i] === 255 && data[i+1] === 0 && data[i+2] === 0 && data[i+3] === 255) count++;
			}
			return count;
		});
		assert.equal(redPixels, expectedRed);
	});
}
