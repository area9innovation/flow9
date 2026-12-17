// With Playwright and Chrome available, compile tests/html2form_picture_svg_test.flow
// with html=picture.html, then run: PICTURE_HTML=picture.html node --test tests/js/svg_picture.test.js
const { before, after, test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const { setTimeout: delay } = require('node:timers/promises');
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

async function openPicture(t, url, scale = 1, body, contentType = 'image/svg+xml', requests = [], options = {}) {
	const context = await browser.newContext({ deviceScaleFactor: scale, serviceWorkers: 'block' });
	t.after(() => context.close());
	if (options.cookies) await context.addCookies(options.cookies);
	const asset = url && new URL(url);
	if (asset) asset.hash = '';
	await context.route('**/*', async route => {
		const request = new URL(route.request().url());
		if (request.origin === pageOrigin && request.pathname === '/index.html') {
			const headers = options.csp ? {'content-security-policy': options.csp} : {};
			return route.fulfill({ contentType: 'text/html', body: html, headers });
		}
		if (asset && request.href === asset.href) {
			requests.push(route.request().resourceType());
			const headers = options.cors === false ? {} : options.cors === 'anonymous'
				? {'access-control-allow-origin': '*'}
				: {'access-control-allow-origin': pageOrigin, 'access-control-allow-credentials': 'true'};
			const responseBody = typeof body === 'function' ? await body(route.request()) : body ?? pictures[request.pathname];
			return route.fulfill({ contentType, headers: {...headers, ...options.headers}, body: responseBody });
		}
		return route.abort();
	});
	const page = await context.newPage();
	const params = new URLSearchParams({ renderer: 'html', accessenabled: '1', picture: url, ...options.params });
	await page.goto(`${pageOrigin}/index.html?${params}`);
	await page.waitForFunction(() => document.title === 'Picture loaded' || document.title === 'SVG picture test passed' || document.title.startsWith('Preload'));
	return page;
}

const atlas = extra => `<svg xmlns="http://www.w3.org/2000/svg" width="8" height="4">
<view id="right.view" viewBox="4 0 4 4" preserveAspectRatio="none"/>
<rect width="4" height="4" fill="blue"/><rect x="4" width="4" height="4" fill="red"/>${extra}</svg>`;
const repair = `<image x="6" width="1" height="1" href="data:img/png;base64,${redPng}"/>`;
const foreign = '<foreignObject width="1" height="1"/>';
const inlineAtlas = 'data:image/svg+xml;base64,' + Buffer.from(atlas(repair)).toString('base64') + '#right.view';

async function repeatHtml(page, url, action) {
	return page.evaluate(async ({url, action}) => {
		if (action === 'clear') FlowSprite.clearPictureRequestCache();
		if (action === 'disable') HttpSupport.enableCORSCredentials(false);
		const clip = RenderSupport.makePicture(url, false, () => {}, () => {}, false, '', []);
		const img = clip.nativeWidget;
		await new Promise((resolve, reject) => {
			const timer = setTimeout(() => reject(Error('picture did not load')), 3000);
			img.addEventListener('load', () => { clearTimeout(timer); resolve(); }, {once:true});
			img.addEventListener('error', () => reject(Error('picture failed')), {once:true});
		});
		const ctx = document.createElement('canvas').getContext('2d');
		ctx.drawImage(img, 0, 0);
		const result = [img.src === url, ...ctx.getImageData(0, 0, 1, 1).data];
		clip.destroy();
		return result;
	}, {url, action});
}

test('an immutable plain SVG keeps native views and honors cache and credential resets', async t => {
	const requests = [], url = pageOrigin + '/atlas.SvG?v=1';
	const page = await openPicture(t, url, 1, atlas(''), 'image/svg+xml', requests, {
		params:{credentials:'on'}, csp:"img-src 'self'", headers:{'cache-control':'public, max-age=600, immutable', date:new Date().toUTCString()}
	});
	const inspections = () => requests.filter(kind => kind === 'xhr').length;
	assert.deepEqual(await repeatHtml(page, url + '#right.view'), [true, 255, 0, 0, 255]);
	assert.equal(inspections(), 1);
	assert.deepEqual(await repeatHtml(page, url, 'disable'), [true, 0, 0, 255, 255]);
	assert.equal(inspections(), 2);
	await repeatHtml(page, url, 'clear');
	assert.equal(inspections(), 3);
});

test('a full resource timeline preserves fresh inspection evidence without clearing page history', async t => {
	const requests = [], url = pageOrigin + '/atlas.SvG?format=svg#right.view';
	const page = await openPicture(t, url, 1, atlas(''), 'image/svg+xml', requests, {
		headers:{'cache-control':'public, max-age=600, immutable', date:new Date().toUTCString()}
	});
	await page.route('**/filler?*', route => route.fulfill({body:'ok'}));
	const before = await page.evaluate(async () => {
		// Exhaust Chrome's default capacity with unrelated page activity.
		for (let i = 0; i < 250; ++i) await (await fetch('/filler?' + i)).text();
		FlowSprite.clearPictureRequestCache();
		return performance.getEntriesByType('resource').map(e => e.name);
	});
	assert.equal(before.length,250);
	requests.length = 0;
	for (let i = 0; i < 2; ++i) assert.deepEqual(await repeatHtml(page,url), [true,255,0,0,255]);
	assert.equal(requests.filter(kind => kind === 'xhr').length,1);
	assert.deepEqual(await page.evaluate(() => performance.getEntriesByType('resource').map(e => e.name)),before);
	// With neither an observer nor a place on the timeline, do not guess age.
	await page.evaluate(() => { window.PerformanceObserver = undefined; FlowSprite.clearPictureRequestCache(); });
	requests.length = 0;
	for (let i = 0; i < 2; ++i) assert.deepEqual(await repeatHtml(page,url), [true,255,0,0,255]);
	assert.equal(requests.filter(kind => kind === 'xhr').length,2);
});

test('an inspection from HTTP cache cannot restart an immutable lifetime', async t => {
	// Routing disables the HTTP cache. Use real loopback responses, including a
	// server clock two seconds ahead, and change bytes only after max-age.
	const inner = Buffer.from(svg(rectangle)).toString('base64');
	const layer = `<image x="4" width="4" height="4" preserveAspectRatio="none" href="data:img/svg+xml;base64,${inner}"/>`;
	const requests = new Map();
	const server = http.createServer((req,res) => {
		if (req.url.startsWith('/?')) return res.writeHead(200, {
			'Content-Type':'text/html', 'Content-Security-Policy':"default-src 'self' 'unsafe-inline' 'unsafe-eval' data: blob:"
		}).end(html);
		if (!req.url.startsWith('/atlas.SvG?')) return res.writeHead(404).end();
		const now = Date.now();
		if (!requests.has(req.url)) requests.set(req.url, []);
		const times = requests.get(req.url);
		times.push(now);
		const body = atlas(now - times[0] >= 4000 ? layer : '').replace('fill="red"','fill="blue"');
		res.writeHead(200, {'Content-Type':'image/svg+xml', 'Content-Length':Buffer.byteLength(body),
			'Cache-Control':'public, max-age=4, immutable', 'Date':new Date(now + 2000).toUTCString()}).end(body);
	});
	await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
	t.after(() => server.close());
	const origin = `http://127.0.0.1:${server.address().port}`;
	const page = await browser.newPage();
	t.after(() => page.close());
	await page.goto(origin + '/?renderer=html&picture_fixture=ready');
	await page.waitForFunction(() => document.title === 'Picture fixture ready');
	const urls = ['miss','hit'].map(id => origin + '/atlas.SvG?format=svg&id=' + id + '#right.view');
	for (const url of urls) await page.evaluate(async u => (await fetch(u)).text(), url);
	// Also exercise a real network inspection followed by eviction of the
	// decoded image. A second, cached inspection must not extend the first.
	const evicted = origin + '/atlas.SvG?format=svg&id=evicted#right.view';
	await repeatHtml(page,evicted);
	urls.push(evicted);
	const start = Date.now();
	await delay(2400);
	await page.evaluate(async u => (await fetch(u)).text(), evicted);
	for (const url of urls) assert.deepEqual(await repeatHtml(page,url), [true,0,0,255,255]);
	await delay(Math.max(0, start + 4200 - Date.now()));
	for (const [i,url] of urls.entries()) {
		await page.evaluate(async ({url,decode}) => {
			await (await fetch(url, {cache:'reload'})).text();
			if (decode) {
				const image = new Image(); image.src = url; await image.decode();
			}
		}, {url,decode:i !== 0});
		assert.deepEqual(await repeatHtml(page,url), [false,255,0,0,255]);
	}
	assert.deepEqual([...requests.values()].map(times => times.length), [2,2,2]);
});

for (const headers of [{'cache-control':'no-store'}, {'cache-control':'public, max-age=60, immutable', age:'120'},
	{'cache-control':'public, max-age=60, immutable', vary:'Cookie'}]) {
	test(`inspect a changed SVG again: ${JSON.stringify(headers)}`, async t => {
		const url = pageOrigin + '/file.php?format=svg#right.view';
		let changed = false;
		const page = await openPicture(t, url, 1, () => atlas(changed ? repair : ''), 'image/svg+xml', [], {
			headers: {...headers, date:new Date().toUTCString()}
		});
		changed = true;
		assert.deepEqual(await repeatHtml(page, url), [false, 255, 0, 0, 255]);
	});
}

test('a decoded replacement at a fresh mutable URL still needs its legacy image layer', async t => {
	const url = pageOrigin + '/atlas.SvG?format=svg#right.view';
	let body = atlas('');
	const page = await openPicture(t, url, 1, () => body, 'image/svg+xml', [], {
		headers: {'cache-control':'public, max-age=600', date:new Date().toUTCString()}
	});
	const inner = Buffer.from(svg(rectangle)).toString('base64');
	body = atlas(`<image x="4" width="4" height="4" preserveAspectRatio="none" href="data:img/svg+xml;base64,${inner}"/>`).replace('fill="red"','fill="blue"');
	await page.evaluate(async url => {
		await (await fetch(url, {cache:'reload'})).text();
		const image = new Image(); image.src = url; await image.decode();
	}, url);
	assert.deepEqual(await repeatHtml(page, url), [false, 255, 0, 0, 255]);
});

for (const source of ['/file?format=svg', '/atlas.SvG']) {
	test(`native SVG display when CSP disallows conversion: ${source}`, async t => {
		const url = pageOrigin + source + '#right.view';
		const requests = [];
		let body = atlas(foreign);
		const page = await openPicture(t, url, 1, () => body, 'image/svg+xml', requests, {
			csp:"img-src 'self'; connect-src 'self'"
		});
		assert.deepEqual(await page.locator('img.nativeWidget').evaluate(img => [img.src,img.naturalWidth]), [url,8]);
		body = atlas(''); // A native foreignObject image can display but taints readback.
		const before = requests.length;
		assert.deepEqual(await canvasPixel(page, url, true), [8,4,255,0,0,255]);
		assert.equal(requests.slice(before).filter(x => x === 'xhr').length, 1);
	});
}

test('header pictures inspect their queued response once and isolate pending and kept requests', async t => {
	const url = pageOrigin + '/header?format=svg#right.view';
	const reads = [];
	const page = await openPicture(t, url, 1, async request => {
		const palette = await request.headerValue('X-Palette');
		if (palette) reads.push([palette, await request.headerValue('keepInRequestCache')]);
		return atlas(palette === 'repair' ? repair : '').replace('fill="red"', palette === 'blue' ? 'fill="blue"' : 'fill="red"');
	}, 'image/svg+xml', [], {params:{credentials:'on'}});
	const results = await page.evaluate(async url => {
		const owner = new PIXI.Container();
		async function load(palette, keep = false) {
			const headers = [['X-Palette',palette]];
			if (keep) headers.push(['keepInRequestCache','true']);
			const clip = RenderSupport.makePicture(url, false, () => {}, () => {}, false, '', headers);
			owner.addChild(clip);
			const img = clip.nativeWidget;
			await new Promise((resolve,reject) => {
				const timer = setTimeout(() => reject(Error('queued image timed out')),3000);
				img.addEventListener('load', () => { clearTimeout(timer); resolve(); }, {once:true});
			});
			const ctx = document.createElement('canvas').getContext('2d');
			ctx.drawImage(img,0,0);
			const result = [img.src.split(':')[0], ctx.getImageData(0,0,1,1).data[0]];
			owner.removeChild(clip);
			clip.destroy();
			return result;
		}
		const batch = await Promise.all([load('blue',true),load('blue'),load('red'),load('repair')]);
		batch.push(await load('blue',true));
		HttpSupport.enableCORSCredentials(false);
		batch.push(await load('blue',true));
		FlowSprite.clearPictureRequestCache();
		batch.push(await load('blue'));
		return batch;
	}, url);
	assert.deepEqual(results, [['blob',0],['blob',0],['blob',255],['data',255],['blob',0],['blob',0],['blob',0]]);
	assert.deepEqual(reads.sort(), ['blue','blue','blue','red','repair'].map(value => [value,null]));
});

test('a kept header picture survives reattachment on either side of the removal microtask', async t => {
	const url = pageOrigin + '/keep?format=svg#right.view', requests = [];
	const page = await openPicture(t, url, 1, async request => {
		const red = await request.headerValue('X-Palette') === 'red';
		return atlas('').replace('fill="red"', red ? 'fill="red"' : 'fill="blue"');
	}, 'image/svg+xml', requests, {headers:{'cache-control':'public, max-age=600'}});
	requests.length = 0;
	const results = await page.evaluate(async url => {
		const root = RenderSupport.mainRenderClip(), other = RenderSupport.makeClip();
		root.addChild(other);
		const headers = [['keepInRequestCache','true'],['X-Palette','red']];
		const results = [], live = new Set(), create = URL.createObjectURL, revoke = URL.revokeObjectURL;
		URL.createObjectURL = blob => { const src = create(blob); live.add(src); return src; };
		URL.revokeObjectURL = src => { live.delete(src); revoke(src); };
		for (const order of ['prime','sync','before','after','repeat','later']) {
			const events = [];
			const clip = RenderSupport.makePicture(url,false,(w,h) => events.push([w,h]), e => events.push(e),false,'',headers);
			root.addChild(clip);
			const attach = () => other.addChild(clip);
			if (order === 'before' || order === 'repeat') queueMicrotask(attach);
			if (order !== 'prime') root.removeChild(clip);
			if (order === 'sync') attach();
			if (order === 'after') queueMicrotask(attach);
			if (order === 'later') setTimeout(attach, 0);
			if (order === 'repeat') queueMicrotask(() => { root.addChild(clip); attach(); });
			const deadline = performance.now()+3000;
			while (!events.length && performance.now() < deadline) await new Promise(requestAnimationFrame);
			if (!clip.loaded) throw Error(`no loaded picture: ${order} ${JSON.stringify(events)}`);
			const ctx = document.createElement('canvas').getContext('2d');
			ctx.drawImage(clip.nativeWidget,0,0);
			const red = ctx.getImageData(0,0,1,1).data[0];
			clip.parent.removeChild(clip);
			await Promise.resolve();
			clip.destroy();
			results.push([events,red,live.size]);
		}
		FlowSprite.clearPictureRequestCache();
		root.removeChild(other); other.destroy();
		return results;
	},url);
	assert.deepEqual(results,Array.from({length:6}, () => [[[8,4]],255,0]));
	assert.deepEqual(requests,['xhr']);
});

test('moving a header picture preserves its blob and removing a shared consumer releases it', async t => {
	const url = pageOrigin + '/move?format=svg#right.view';
	const requests = [];
	const page = await openPicture(t, url, 1, async request => {
		const red = await request.headerValue('X-Palette') === 'red';
		return atlas('').replace('fill="red"', red ? 'fill="red"' : 'fill="blue"');
	}, 'image/svg+xml', requests, {headers:{'cache-control':'no-store'}});
	requests.length = 0;
	const result = await page.evaluate(async url => {
		const owner = RenderSupport.mainRenderClip(), events = [], live = new Set();
		const make = name => owner.addChild(RenderSupport.makePicture(url, false,
			(w,h) => events.push([name,w,h]), e => events.push(e), false, '', [['X-Palette','red']]));
		const create = URL.createObjectURL, revoke = URL.revokeObjectURL, read = FileReader.prototype.readAsText;
		URL.createObjectURL = b => { const src = create(b); live.add(src); return src; };
		URL.revokeObjectURL = src => { live.delete(src); revoke(src); };
		let moved = 0;
		const first = make('first'), second = make('second');
		owner.removeChild(second); // no destroy, same pending GET as first
		owner.addChildAt(first,0);
		FileReader.prototype.readAsText = function(...args) {
			this.addEventListener('loadstart', () => { moved++; owner.addChildAt(first,0); }, {once:true});
			return read.apply(this,args);
		};
		async function pixel(clip) {
			const deadline = performance.now() + 3000;
			while (!clip.loaded && performance.now() < deadline) await new Promise(requestAnimationFrame);
			const ctx = document.createElement('canvas').getContext('2d');
			ctx.drawImage(clip.nativeWidget,0,0);
			return [clip.nativeWidget.src.startsWith('blob:'), ctx.getImageData(0,0,1,1).data[0]];
		}
		const a = await pixel(first);
		FileReader.prototype.readAsText = read;
		owner.removeChild(first);
		await Promise.resolve();
		const afterFirst = live.size;
		owner.addChild(second); // later reattachment starts a fresh generation
		const b = await pixel(second);
		owner.removeChild(second);
		await Promise.resolve();
		return {events, moved, a, b, afterFirst, remaining:live.size};
	},url);
	assert.deepEqual(requests,['xhr','xhr']);
	assert.deepEqual(result,{events:[['first',8,4],['second',8,4]],moved:1,a:[true,255],b:[true,255],afterFirst:0,remaining:0});
});

// Exercise the canvas texture with the same normal response bytes as the HTML widget.
// The stage's public snapshot API is checked separately below.
async function canvasPixel(page, url, originalSource = false) {
	return page.evaluate(async ({url, originalSource}) => {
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
		if (originalSource && image.src !== url) throw Error('Expected the original canvas image URL: ' + image.src);
		const ctx = document.createElement('canvas').getContext('2d');
		ctx.drawImage(image, 0, 0);
		return [image.naturalWidth || image.width, image.naturalHeight || image.height, ...ctx.getImageData(0, 0, 1, 1).data];
	}, {url, originalSource});
}
for (const [source, extra, contentType, origin = pageOrigin] of [
	['/atlas.SvG?kind=repair#right.view', repair, 'image/svg+xml'],
	['/atlas.SvG?kind=converted#right.view', foreign, 'image/svg+xml'],
	['/file.php?file=atlas.svg', foreign, 'image/svg+xml'],
	['/file.php?file=atlas.svg&v=1#right.view', foreign, 'image/svg+xml'],
	['/file.php?file=atlas.svg#right.view', foreign, 'image/svg+xml', imageOrigin],
	['/file.php?asset=atlas%2ESvG&v=2#svgView(viewBox(4,0,4,4);preserveAspectRatio(none))', foreign, 'image/svg+xml'],
	['/file.php?format=svg#right.view', repair, 'application/xml'],
	['/file.php?format=svg#right.view', '', 'application/xml', imageOrigin],
	['/file.php?id=42#right.view', foreign, 'image/svg+xml'],
	[inlineAtlas, repair, 'image/svg+xml', ''],
]) {
	test(`display and snapshot retain the SVG view: ${source === inlineAtlas ? 'inline atlas' : origin + source}`, async t => {
		const requests = [];
		const page = await openPicture(t, origin + source, 1, atlas(extra), contentType, requests);
		if (contentType === 'application/xml') assert.deepEqual(requests, ['xhr']);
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
		assert.deepEqual(await canvasPixel(page, url, true), [1, 1, 255, 0, 0, 255]);
		assert.equal(requests.slice(before).filter(type => type === 'xhr').length, inspect ? 1 : 0);
	});
}

for (const origin of [pageOrigin, imageOrigin]) {
	test(`unattached PNG preload stores its dimensions: ${origin}`, async t => {
		const requests = [];
		const page = await openPicture(t, origin + '/file.php?id=42', 1, Buffer.from(redPng, 'base64'), 'image/png', requests,
			{params:{preload:'1',credentials:'on'},cors:false,csp:`img-src 'self' ${imageOrigin}; connect-src 'self' data:`});
		assert.equal(await page.title(), 'Preloaded 1x1');
		assert.deepEqual(requests, ['image']);
	});
}
test('unattached XML SVG preload completes after inspection', async t => {
	const requests = [];
	const page = await openPicture(t, pageOrigin + '/file.php?format=svg#right.view', 1, atlas(''), 'application/xml', requests, {params:{preload:'1'}});
	assert.equal(await page.title(), 'Preloaded 8x4');
	assert.deepEqual(requests, ['xhr']);
});

for (const credentials of ['off', 'on']) for (const source of ['/file.php?id=42', '/file.php?file=atlas.svg', '/download?file=atlas.svg']) {
	test(`img-src allows the original bitmap, credentials ${credentials}: ${source}`, async t => {
		const url = imageOrigin + source;
		const requests = [];
		const page = await openPicture(t, url, 1, Buffer.from(redPng, 'base64'), 'image/png', requests, {
			params:{credentials},csp:`img-src 'self' ${imageOrigin}; connect-src 'self' data: ${imageOrigin}`
		});
		assert.deepEqual(await canvasPixel(page, url, true), [1, 1, 255, 0, 0, 255]);
		if (source.includes('id=')) assert.ok(!requests.includes('xhr'));
	});
}

test('HTML can display an allowed source without permission to inspect its bytes', async t => {
	const url = imageOrigin + '/file.php?file=atlas.svg';
	const page = await openPicture(t, url, 1, Buffer.from(redPng, 'base64'), 'image/png', [], {
		params:{credentials:'on'},cors:false,csp:`img-src ${imageOrigin}; connect-src 'self' data:`
	});
	assert.deepEqual(await page.locator('img.nativeWidget').evaluate(img => [img.src, img.naturalWidth, img.naturalHeight]), [url, 1, 1]);
});

test('anonymous canvas image still loads when credentialed inspection is refused', async t => {
	const url = imageOrigin + '/download?file=atlas.svg';
	const page = await openPicture(t, url, 1, Buffer.from(redPng, 'base64'), 'image/png', [], {
		params:{credentials:'on'},cors:'anonymous',csp:`img-src ${imageOrigin}; connect-src 'self' data: ${imageOrigin}`
	});
	assert.deepEqual(await canvasPixel(page, url, true), [1, 1, 255, 0, 0, 255]);
});

for (const enabled of [true, false]) {
	test(`Flow owns Pixi's fragment-triggered SVG request, credentials ${enabled}`, async t => {
		// Different origins on the same site: an ordinary palette cookie distinguishes the
		// two XHR modes without depending on third-party cookie settings or a live server.
		const origin = pageOrigin + ':8443', url = origin + '/image?id=7';
		const reads = [];
		const body = async request => {
			const red = (await request.headerValue('cookie')) === 'palette=red';
			if (request.resourceType() === 'xhr') reads.push(red);
			return `<svg xmlns="http://www.w3.org/2000/svg" width="8" height="4"><view id="sample.svg" viewBox="4 0 4 4" preserveAspectRatio="none"/><rect width="8" height="4" fill="blue"/><rect x="4" width="4" height="4" fill="${red ? 'red' : 'blue'}"/></svg>`;
		};
		const page = await openPicture(t, url + '#sample.svg', 1, body, 'image/svg+xml', [], {
			params: {credentials: enabled ? 'on' : 'off'}, cookies: [{name:'palette', value:'red', url:origin+'/', sameSite:'Lax'}]
		});
		assert.deepEqual(reads, []); // HTML used a normal image.
		const canvasPage = new URL(page.url());
		canvasPage.searchParams.set('renderer', 'canvas');
		canvasPage.searchParams.set('picture_fixture', 'ready');
		await page.goto(canvasPage.href);
		await page.waitForFunction(() => document.title === 'Picture fixture ready');
		const blue = [8, 4, 0, 0, 255, 255];
		assert.deepEqual(await canvasPixel(page, url + '#sample.svg'), enabled ? [8, 4, 255, 0, 0, 255] : blue);
		for (const suffix of ['', '#east.view', '#photo.png?label=sample.svg']) {
			assert.deepEqual(await canvasPixel(page, url + suffix, true), blue);
		}
		assert.deepEqual(reads, [enabled]);
		await page.evaluate(url => new Promise((resolve, reject) => {
			const texture = PIXI.Texture.fromImage(url, true);
			const timeout = setTimeout(() => reject(Error('page texture did not load')), 3000);
			texture.baseTexture.once('loaded', () => { clearTimeout(timeout); resolve(); });
			texture.baseTexture.once('error', () => { clearTimeout(timeout); reject(Error('page texture failed')); });
		}), url + '#page.svg');
		assert.deepEqual(reads, [enabled, false]); // A separate page-created Pixi texture retains its default.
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
