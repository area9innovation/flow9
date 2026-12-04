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

async function openPicture(t, url, scale = 1, body, contentType = 'image/svg+xml', requests = []) {
	const context = await browser.newContext({ deviceScaleFactor: scale, serviceWorkers: 'block' });
	t.after(() => context.close());
	const asset = url && new URL(url);
	if (asset) asset.hash = '';
	await context.route('**/*', route => {
		const request = new URL(route.request().url());
		if (request.origin === pageOrigin && request.pathname === '/index.html') {
			return route.fulfill({ contentType: 'text/html', body: html });
		}
		if (asset && request.href === asset.href) {
			requests.push(route.request().resourceType());
			return route.fulfill({ contentType, headers: { 'access-control-allow-origin': pageOrigin }, body: body ?? pictures[request.pathname] });
		}
		return route.abort();
	});
	const page = await context.newPage();
	const params = new URLSearchParams({ renderer: 'html', accessenabled: '1', picture: url });
	await page.goto(`${pageOrigin}/index.html?${params}`);
	await page.waitForFunction(() => document.title === 'Picture loaded' || document.title === 'SVG picture test passed');
	return page;
}

const atlas = extra => `<svg xmlns="http://www.w3.org/2000/svg" width="8" height="4">
<view id="right.view" viewBox="4 0 4 4" preserveAspectRatio="none"/>
<rect width="4" height="4" fill="blue"/><rect x="4" width="4" height="4" fill="red"/>${extra}</svg>`;
const repair = `<image x="6" width="1" height="1" href="data:img/png;base64,${redPng}"/>`;
const foreign = '<foreignObject width="1" height="1"/>';
const inlineAtlas = 'data:image/svg+xml;base64,' + Buffer.from(atlas(repair)).toString('base64') + '#right.view';

// Exercise the canvas texture with the same normal response bytes as the HTML widget.
// The stage's public snapshot API is checked separately below.
async function canvasPixel(page, url) {
	return page.evaluate(async url => {
		RenderSupport.RendererType = 'canvas';
		const sprite = RenderSupport.makePicture(url, false, () => {}, () => {}, false, '', []);
		new PIXI.Container().addChild(sprite);
		const image = await new Promise((resolve, reject) => {
			const deadline = performance.now() + 3000;
			function ready() {
				const source = sprite.texture.baseTexture.source;
				if (sprite.texture !== PIXI.Texture.EMPTY && (source?.naturalWidth || source instanceof HTMLCanvasElement)) resolve(source);
				else if (sprite.failed || performance.now() >= deadline) reject(Error('canvas picture did not decode'));
				else requestAnimationFrame(ready);
			}
			ready();
		});
		const ctx = document.createElement('canvas').getContext('2d');
		ctx.drawImage(image, 0, 0);
		return [image.naturalWidth || image.width, image.naturalHeight || image.height, ...ctx.getImageData(0, 0, 1, 1).data];
	}, url);
}
for (const [source, extra, contentType, origin = pageOrigin] of [
	['/atlas.SvG?kind=repair#right.view', repair, 'image/svg+xml'],
	['/atlas.SvG?kind=converted#right.view', foreign, 'image/svg+xml'],
	['/file.php?file=atlas.svg', foreign, 'image/svg+xml'],
	['/file.php?file=atlas.svg&v=1#right.view', foreign, 'image/svg+xml'],
	['/file.php?file=atlas.svg#right.view', foreign, 'image/svg+xml', imageOrigin],
	['/file.php?asset=atlas%2ESvG&v=2#svgView(viewBox(4,0,4,4);preserveAspectRatio(none))', foreign, 'image/svg+xml'],
	['/file.php?format=svg#right.view', repair, 'application/xml'],
	['/file.php?id=42#right.view', foreign, 'image/svg+xml'],
	[inlineAtlas, repair, 'image/svg+xml', ''],
]) {
	test(`display and snapshot retain the SVG view: ${source === inlineAtlas ? 'inline atlas' : source}`, async t => {
		const page = await openPicture(t, origin + source, 1, atlas(extra), contentType);
		const pixels = await page.evaluate(async () => {
			function read(image) {
				const ctx = document.createElement('canvas').getContext('2d');
				ctx.drawImage(image, 0, 0);
				return [image.naturalWidth, image.naturalHeight, ...ctx.getImageData(0, 0, 8, 4).data];
			}
			const displayed = read(document.querySelector('img.nativeWidget'));
			const snapshot = new Image();
			snapshot.src = await new Promise(done => RenderSupport.getClipSnapshot(RenderSupport.mainRenderClip(), done));
			await snapshot.decode();
			return [displayed, read(snapshot)];
		});
		const selected = new URL(origin + source).hash !== '';
		const red = [255, 0, 0, 255], blue = [0, 0, 255, 255];
		const expected = [8, 4, ...Array.from({length: 32}, (_, pixel) => selected || pixel % 8 >= 4 ? red : blue).flat()];
		for (const image of pixels) assert.deepEqual(image, expected);
		assert.deepEqual(await canvasPixel(page, origin + source), [8, 4, ...(selected ? red : blue)]);
	});
}

for (const [source, inspect] of [['/photo.png?label=other.SvG', false], ['/file.php?file=photo.png', false], ['/file.php?file=atlas.svg', true]]) {
	test(`bitmap response stays an ordinary image: ${source}`, async t => {
		const requests = [];
		const url = pageOrigin + source;
		const page = await openPicture(t, url, 1, Buffer.from(redPng, 'base64'), 'image/png', requests);
		assert.equal(requests.includes('xhr'), inspect);
		assert.deepEqual(await page.locator('img.nativeWidget').evaluate(img => {
			const ctx = document.createElement('canvas').getContext('2d');
			ctx.drawImage(img, 0, 0);
			return [img.src, img.naturalWidth, img.naturalHeight, ...ctx.getImageData(0, 0, 1, 1).data];
		}), [url, 1, 1, 255, 0, 0, 255]);
		const before = requests.length;
		assert.deepEqual(await canvasPixel(page, url), [1, 1, 255, 0, 0, 255]);
		if (inspect) assert.deepEqual(requests.slice(before), ['xhr']);
	});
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
