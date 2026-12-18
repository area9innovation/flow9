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

async function openPicture(t, url, scale = 1, options = {}) {
	const context = await browser.newContext({ deviceScaleFactor: scale, serviceWorkers: 'block' });
	t.after(() => context.close());
	if (options.cookies) await context.addCookies(options.cookies);
	await context.route('**/*', async route => {
		const request = new URL(route.request().url());
		if (request.origin === pageOrigin && request.pathname === '/index.html') {
			return route.fulfill({ contentType: 'text/html', body: html, headers: options.csp ? {'content-security-policy': options.csp} : {} });
		}
		if (request.href === url.split('#')[0]) {
			if (!options.body) {
				return route.fulfill({ contentType: 'image/svg+xml', headers: { 'access-control-allow-origin': pageOrigin }, body: pictures[request.pathname] });
			}
			if (options.reads) options.reads.push([route.request().resourceType(), await route.request().headerValue('cookie')]);
			return route.fulfill({ contentType: options.type || 'image/svg+xml', headers: { 'access-control-allow-origin': pageOrigin,
				'access-control-allow-credentials': 'true', 'cache-control': 'no-store' }, body: options.body });
		}
		return route.abort();
	});
	const page = await context.newPage();
	const params = new URLSearchParams({ renderer: 'html', accessenabled: '1', picture: url, ...options.params });
	await page.goto(`${pageOrigin}/index.html?${params}`);
	await page.waitForFunction(() => document.title === 'Picture loaded' || document.title === 'SVG picture test passed' || document.title.startsWith('Preloaded '));
	return page;
}

const atlas = `<svg xmlns="http://www.w3.org/2000/svg" width="8" height="4">
<view id="right.view" viewBox="4 0 4 4" preserveAspectRatio="none"/>
<view id="right.SvG" viewBox="4 0 4 4" preserveAspectRatio="none"/>
<rect width="4" height="4" fill="blue"/><rect x="4" width="4" height="4" fill="red"/></svg>`;

for (const suffix of ['/atlas.svg', '/atlas.SvG', '/image?format=svg', '/file.php?file=atlas.svg']) {
	test(`HTML keeps its original image requests, view and snapshot: ${suffix}`, async t => {
		const reads = [], url = pageOrigin + suffix + '#right.view';
		const page = await openPicture(t, url, 1, {body: atlas, reads, params:{credentials:'on'}, csp:"img-src 'self' data:"});
		assert.deepEqual(reads.map(r => r[0]), suffix.includes('.svg') ? ['xhr','image'] : ['image']);
		const pixels = await page.evaluate(async () => {
			function red(image) {
				const ctx = document.createElement('canvas').getContext('2d');
				ctx.drawImage(image, 0, 0);
				return [image.naturalWidth, image.naturalHeight, ...ctx.getImageData(0, 0, 8, 4).data];
			}
			const displayed = document.querySelector('img.nativeWidget'), snapshot = new Image();
			snapshot.src = await new Promise(done => RenderSupport.getClipSnapshot(RenderSupport.mainRenderClip(), done));
			await snapshot.decode();
			return [displayed.src, red(displayed), red(snapshot)];
		});
		const red = [8,4,...Array(32).fill([255,0,0,255]).flat()];
		assert.deepEqual(pixels, [url,red,red]);
	});
}

for (const enabled of [true,false]) for (const suffix of ['/atlas.SvG#right.view', '/image?id=7#right.SvG', '/image?format=svg#right.view']) {
	test(`Pixi sizing on behalf of Flow: ${suffix}, credentials ${enabled}`, async t => {
		const origin = pageOrigin + ':8443', url = origin + suffix, reads = [];
		const page = await openPicture(t, url, 1, {body:atlas, reads, params:{credentials:enabled?'on':'off'},
			cookies:[{name:'palette',value:'red',url:origin+'/',sameSite:'Lax'}], csp:`img-src ${origin}`});
		assert.deepEqual(reads.map(r => r[0]), ['image']);
		const canvas = new URL(page.url());
		canvas.searchParams.set('renderer','canvas');
		canvas.searchParams.set('picture_fixture','ready');
		await page.goto(canvas.href);
		await page.waitForFunction(() => document.title === 'Picture fixture ready');
		reads.length = 0;
		const pixels = await page.evaluate(async url => {
			const clip = new PIXI.Container().addChild(RenderSupport.makePicture(url,false,()=>{},()=>{},false,'',[]));
			const read = async texture => {
				const base = texture.baseTexture;
				if (!base.hasLoaded) await new Promise((ok,fail) => {
					const timer = setTimeout(() => fail(Error('texture timeout: ' + url)),3000);
					base.once('loaded',() => { clearTimeout(timer); ok(); });
					base.once('error',() => fail(Error('texture error: ' + url)));
				});
				const ctx = document.createElement('canvas').getContext('2d');
				ctx.drawImage(base.source,0,0);
				return [texture.width,texture.height,...ctx.getImageData(0,0,1,1).data];
			};
			return [await read(clip.texture), await read(PIXI.Texture.fromImage(url,true))];
		},url);
		assert.deepEqual(pixels,Array(2).fill([8,4,255,0,0,255]));
		assert.deepEqual(reads.filter(r => r[0] === 'xhr').map(r => r[1]), suffix.includes('.SvG') ? [enabled?'palette=red':null,null] : []);
	});
}

test('native PNG preload with a query and a restrictive image policy', async t => {
	const reads = [];
	const page = await openPicture(t, pageOrigin + '/photo.png?label=other.SvG', 1, {reads, body: Buffer.from(redPng,'base64'),
		type:'image/png', params:{preload:'1',credentials:'on'}, csp:"img-src 'self'"});
	assert.equal(await page.title(),'Preloaded 1x1');
	assert.deepEqual(reads.map(r => r[0]),['image']);
});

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
