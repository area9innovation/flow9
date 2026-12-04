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
  const dynamicBitmap = picture('download?file=atlas.svg');
  const bitmapRequest = calls.at(-1);
  bitmapRequest.contentType = 'image/png'; bitmapRequest.readyState = 2; bitmapRequest.onreadystatechange();
  const bitmapBytes = await (await fetch(pixelPng)).arrayBuffer();
  check(bitmapRequest.responseType, 'arraybuffer'); deliver(bitmapRequest, bitmapBytes);
  await loaded(dynamicBitmap.texture.baseTexture.source);
  check(dynamicBitmap.texture.width, png.texture.width); check(calls.length, beforeBitmap + 1);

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

  // The HTML renderer's legacy image repair uses the same filename rule.
  f.pictureRenderer('html');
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
  f.pictureRenderer('canvas');
}
