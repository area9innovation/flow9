async function checkFlowPictures(f) {
  const xml = '<svg xmlns="http://www.w3.org/2000/svg" width="8" height="4">' +
    '<view id="right.view" viewBox="4 0 4 4" preserveAspectRatio="none"/>' +
    '<rect width="4" height="4" fill="blue"/><rect x="4" width="4" height="4" fill="red"/></svg>';
  const stage = new PIXI.Container();
  const picture = url => stage.addChild(f.picture(url, false, noop, noop, false, '', []));
  f.pictureRenderer('canvas');
  async function loaded(image) {
    if (image.complete && image.naturalWidth) return;
    await new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(Error('picture load timed out')), 4000);
      image.addEventListener('load', () => { clearTimeout(timer); resolve(); }, {once:true});
      image.addEventListener('error', () => { clearTimeout(timer); reject(Error('picture load failed')); }, {once:true});
    });
  }
  let run = 0;
  for (const enabled of [true, false, true]) {
    f.enable(enabled);
    for (const suffix of ['lower.svg', 'mixed.SvG', 'mixed.SvG#right.view', `mixed.SvG?v=${run}#right.view`,
        'file.php?file=atlas.svg#right.view', 'file.php?format=svg#right.view', 'file.php?id=42#right.view']) {
      const count = calls.length;
      const clip = picture(suffix);
      // On an unpatched runtime Pixi waits for the image before it makes its own XHR.
      if (calls.length === count) await loaded(clip.texture.baseTexture.source);
      check(calls.length, count + 1);
      const xhr = calls.at(-1);
      check(xhr.url, suffix); check(xhr.withCredentials, enabled);
      xhr.contentType = suffix.includes('format=') ? 'application/xml' : 'image/svg+xml';
      xhr.responseText = xml; deliver(xhr, xml);
      const image = clip.texture.baseTexture.source;
      await loaded(image);
      check(clip.texture.width, 8); check(clip.texture.height, 4);
      const ctx = document.createElement('canvas').getContext('2d');
      ctx.drawImage(image, 0, 0);
      const pixel = ctx.getImageData(2, 2, 1, 1).data;
      check(pixel[0], suffix.includes('#') ? 255 : 0);
      check(pixel[2], suffix.includes('#') ? 0 : 255);
      check(calls.length, count + 1);
    }
    // Page-owned Pixi still issues its own SVG dimension request with its defaults.
    const count = calls.length;
    const url = `mixed.SvG?page=${++run}`;
    const pageTexture = PIXI.Texture.fromImage(url, false);
    await loaded(pageTexture.baseTexture.source);
    check(calls.length, count + 1);
    const xhr = calls.at(-1);
    check(xhr.url, url); check(xhr.withCredentials, false);
    xhr.responseText = xml; deliver(xhr, xml);
    check(pageTexture.width, 8);
  }
  const data = 'data:image/svg+xml;base64,' + btoa(xml);
  const count = calls.length;
  const inline = picture(data);
  await loaded(inline.texture.baseTexture.origSource || inline.texture.baseTexture.source);
  check(calls.length, count); // Pixi can decode this inline without an XHR.
  picture(data + '#picture.svg');
  check(calls.length, count + 1); // Flow's legacy explicit SVG marker still works.
  const pixelPng = document.createElement('canvas').toDataURL('image/png');
  const png = picture(pixelPng + '#picture.svg');
  await loaded(png.texture.baseTexture.source);
  check(calls.length, count + 1);
  const raster = URL.createObjectURL(new Blob([xml], {type:'image/svg+xml'}));
  try {
    const clip = picture(raster + '#photo.png?label=other.SvG');
    await loaded(clip.texture.baseTexture.source);
    check(calls.length, count + 1); // A later query value does not override Pixi's PNG extension.
  } finally { URL.revokeObjectURL(raster); }

  // A file hint is not authoritative: a PNG response must stay decodable and must
  // not go back through Pixi's URL-based SVG dimension request.
  const beforeBitmap = calls.length;
  const bitmap = URL.createObjectURL(await (await fetch(pixelPng)).blob());
  try {
    const url = bitmap + '#atlas.svg';
    const dynamicBitmap = picture(url);
    const bitmapRequest = calls.at(-1); check(bitmapRequest.url, url);
    bitmapRequest.contentType = 'image/png'; deliver(bitmapRequest, '');
    const image = dynamicBitmap.texture.baseTexture.source;
    await loaded(image);
    check(image.src, url); check(dynamicBitmap.texture.width, png.texture.width); check(calls.length, beforeBitmap + 1);
  } finally { URL.revokeObjectURL(bitmap); }

  const errors = [];
  stage.addChild(f.picture('missing.SvG', false, noop, message => errors.push(message), false, '', []));
  const missing = calls.at(-1);
  check(missing.url, 'missing.SvG'); missing.status = 404; deliver(missing, 'Not found');
  check(errors.length, 1);

  const view = picture(data + '#right.view');
  const inlineRequest = calls.at(-1);
  check(inlineRequest.url, data + '#right.view');
  inlineRequest.responseText = xml; deliver(inlineRequest, xml);
  await loaded(view.texture.baseTexture.source);
  const viewCtx = document.createElement('canvas').getContext('2d');
  viewCtx.drawImage(view.texture.baseTexture.source, 0, 0);
  check(viewCtx.getImageData(2, 2, 1, 1).data[0], 255);

  // Cancel once with a queued network event, once between decode and drawframe.
  const cacheSizes = () => [Object.keys(PIXI.utils.TextureCache).length, Object.keys(PIXI.utils.BaseTextureCache).length];
  for (const later of [false,true]) {
    const before = cacheSizes(), events = [], count = calls.length;
    const clip = stage.addChild(f.picture(`move.SvG?later=${later}`, false,
      (w,h) => events.push([w,h]), () => events.push('error'), false, '', []));
    const first = calls.at(-1), late = first.onerror;
    stage.removeChild(clip);
    if (later) await Promise.resolve();
    stage.addChildAt(clip,0);
    stage.addChildAt(clip,0);
    check(calls.length, count + (later ? 2 : 1));
    if (later) late(); // a retired error cannot cancel the second load
    const active = calls.at(-1);
    active.contentType = 'image/svg+xml';
    active.responseText = xml.replace('</svg>', `<desc>move${later}</desc></svg>`);
    deliver(active, active.responseText);
    await loaded(clip.texture.baseTexture.origSource || clip.texture.baseTexture.source);
    stage.addChildAt(clip,0);
    RenderSupport.PixiStage.emit('drawframe');
    check(JSON.stringify(events), '[[8,4]]');
    check(clip.loaded, true);
    stage.removeChild(clip); await Promise.resolve();
    check(JSON.stringify(cacheSizes()), JSON.stringify(before));
    clip.destroy();
  }
  for (const pending of ['load','error','frame']) {
    const before = cacheSizes();
    const events = [];
    const clip = stage.addChild(f.picture(`cancel.SvG?pending=${pending}`, false,
      () => events.push('metrics'), () => events.push('error'), false, '', []));
    const request = calls.at(-1), late = pending === 'error' ? request.onerror : request.onload;
    request.contentType = 'image/svg+xml';
    request.responseText = xml.replace('</svg>', `<desc>${pending}</desc></svg>`);
    if (pending === 'frame') {
      deliver(request, request.responseText);
      await loaded(clip.texture.baseTexture.origSource || clip.texture.baseTexture.source);
    }
    stage.removeChild(clip); clip.destroy();
    if (pending !== 'frame') late();
    RenderSupport.PixiStage.emit('drawframe');
    check(events.length, 0);
    check(JSON.stringify(cacheSizes()), JSON.stringify(before));
  }

  // The HTML renderer's legacy image repair uses the same filename rule.
  f.pictureRenderer('html');
  // A failed shared read can settle while a move is waiting to finish. The
  // removed consumer must not swallow the error for the moving one or a preload.
  for (const before of [true,false]) {
    const url = `missing.SvG?move=${before}`, callsBefore = calls.length;
    const events = [];
    const make = (id, preload=false) => f.picture(url,false,()=>events.push('unexpected load'),
      () => events.push(id),preload,'',[['X-Palette','red'],['keepInRequestCache','true']]);
    const moving = stage.addChild(make('moving')), removed = stage.addChild(make('removed'));
    const preload = make('preload',true);
    check(calls.length, callsBefore+1);
    const fail = xhr => { xhr.status = 404; deliver(xhr,null); };
    fail(calls.at(-1));
    // Let the download and queue reject, leaving the picture handlers queued.
    await Promise.resolve(); await Promise.resolve();
    const attach = () => stage.addChild(moving);
    if (before) queueMicrotask(attach);
    stage.removeChild(moving); stage.removeChild(removed);
    if (!before) queueMicrotask(attach);
    await new Promise(resolve => setTimeout(resolve,0));
    check(calls.length,callsBefore+(before ? 1 : 2));
    if (!before) fail(calls.at(-1));
    await new Promise(resolve => setTimeout(resolve,0));
    check(JSON.stringify(events.sort()), '["moving","preload"]');
    check(moving.failed,true);
    stage.removeChild(moving); moving.destroy(); removed.destroy(); preload.destroy();
  }
  for (const enabled of [true, false, true]) {
    f.enable(enabled);
    const before = calls.length;
    const clip = picture('mixed.SvG?renderer=html#right.view');
    check(clip.forceSvg, true); check(calls.length, before + 1);
    const xhr = calls.at(-1);
    check(xhr.withCredentials, enabled);
    xhr.responseText = xml.replace('</svg>', '<foreignObject width="1" height="1"/></svg>');
    xhr.contentType = 'image/svg+xml'; deliver(xhr, xhr.responseText);
    await loaded(clip.nativeWidget);
    const ctx = document.createElement('canvas').getContext('2d');
    ctx.drawImage(clip.nativeWidget, 0, 0);
    check(ctx.getImageData(2, 2, 1, 1).data[0], 255);
  }
  const detached = f.picture('file.php?format=svg#right.view', false, noop, noop, false, '', []);
  const pending = calls.at(-1);
  check(detached.parent, null);
  pending.contentType = 'application/xml'; pending.responseText = xml; deliver(pending, xml);
  await loaded(detached.nativeWidget);
  check(detached.nativeWidget.naturalWidth, 8); stage.addChild(detached);
  check(detached.nativeWidget.naturalHeight, 4);

  const disposed = f.picture('file.php?file=unused.svg', false, noop, noop, false, '', []);
  const late = calls.at(-1), oldWidget = disposed.nativeWidget;
  disposed.destroy();
  late.contentType = 'application/xml'; late.responseText = xml; deliver(late, xml);
  check(oldWidget.hasAttribute('src'), false);
  f.pictureRenderer('canvas');
}
