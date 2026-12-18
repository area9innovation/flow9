async function checkFlowPictures(f) {
  const xml = '<svg xmlns="http://www.w3.org/2000/svg" width="8" height="4"><view id="right.SvG" viewBox="4 0 4 4" preserveAspectRatio="none"/><rect width="4" height="4" fill="blue"/><rect x="4" width="4" height="4" fill="red"/></svg>';
  const stage = new PIXI.Container();
  const picture = url => stage.addChild(f.picture(url, false, noop, noop, false, '', []));
  async function loaded(image) {
    await new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(Error('picture load timed out')), 4000);
      image.addEventListener('load', () => { clearTimeout(timer); resolve(); }, {once:true});
      image.addEventListener('error', () => { clearTimeout(timer); reject(Error('picture load failed')); }, {once:true});
    });
  }
  f.pictureRenderer('html');
  // A pending or explicitly kept response is only reusable in its own mode.
  const queued = (palette = 'red') => stage.addChild(f.picture('palette', false, noop, noop, false, '',
    [['X-Palette',palette],['keepInRequestCache','true']]));
  const beforeQueue = calls.length;
  const a = queued();
  const shared = queued('blue'); // The original queue shares by URL within one mode.
  f.enable(false);
  const b = queued();
  check(calls.length,beforeQueue+2);
  const replies = calls.slice(-2);
  for (const [i,xhr] of replies.entries()) {
    check(xhr.withCredentials,i===0);
    deliver(xhr,new Blob([xml.replace('width="8"',`width="${8+i}"`)],{type:'image/svg+xml'}));
  }
  await Promise.all([loaded(a.nativeWidget),loaded(shared.nativeWidget),loaded(b.nativeWidget)]);
  check(a.nativeWidget.naturalWidth,8); check(shared.nativeWidget.naturalWidth,8); check(b.nativeWidget.naturalWidth,9);
  f.enable(true);
  const kept = queued();
  await loaded(kept.nativeWidget);
  check(kept.nativeWidget.naturalWidth,8); check(calls.length,beforeQueue+2);
  for (const clip of [a,shared,b,kept]) stage.removeChild(clip);
  f.pictureRenderer('canvas');
  // Same URL, live textures: the image supplies the selected pixels, the
  // later Pixi XHR supplies dimensions. The page and both modes must coexist.
  const method = PIXI.BaseTexture.prototype._loadSvgSourceUsingXhr;
  for (const first of ['page', 'flow']) {
    const blob = URL.createObjectURL(new Blob([xml], {type:'image/svg+xml'}));
    const url = blob + '#right.SvG';
    const order = first === 'page' ? ['page',true,false] : [true,false,'page'];
    const clips = [];
    for (const owner of order) {
      f.enable(owner !== false);
      const count = calls.length;
      const clip = owner === 'page' ? new PIXI.Sprite(PIXI.Texture.fromImage(url, false)) : picture(url);
      clips.push(clip);
      const base = clip.texture.baseTexture;
      check(calls.length, count);
      await loaded(base.source);
      check(calls.length, count + 1);
      const xhr = calls.at(-1);
      check(xhr.url, url); check(xhr.withCredentials, owner === true);
      deliver(xhr, xml);
      check(clip.texture.width, 8); check(clip.texture.height, 4);
      const ctx = document.createElement('canvas').getContext('2d');
      ctx.drawImage(base.source, 0, 0);
      check(ctx.getImageData(2, 2, 1, 1).data[0], 255);
    }
    f.enable(true);
    const same = picture(url);
    check(same.texture, clips[order.indexOf(true)].texture);
    for (const clip of [...clips, same]) if (clip.parent) stage.removeChild(clip);
    check(PIXI.Texture.fromImage(url, false), clips[order.indexOf('page')].texture);
    check(PIXI.BaseTexture.prototype._loadSvgSourceUsingXhr, method);
    URL.revokeObjectURL(blob);
  }
  const pending = picture('mixed.SvG?toggle');
  f.enable(false);
  await loaded(pending.texture.baseTexture.source);
  check(calls.at(-1).withCredentials, false);
  deliver(calls.at(-1), xml);
  stage.removeChild(pending);

  for (const enabled of [true,false,true]) {
    f.enable(enabled);
    for (const renderer of ['canvas','html']) {
      f.pictureRenderer(renderer);
      const before = calls.length;
      const clip = picture('lower.svg');
      check(calls.length, before + 1);
      const xhr = calls.at(-1);
      check(xhr.withCredentials, enabled);
      xhr.responseText = xml.replace('</svg>', '<foreignObject width="1" height="1"/></svg>');
      xhr.contentType = 'image/svg+xml'; deliver(xhr, xhr.responseText);
      await loaded(clip.nativeWidget || clip.texture.baseTexture.source);
      stage.removeChild(clip);
    }
    const before = calls.length;
    const native = picture('mixed.SvG?format=svg#right.view');
    await loaded(native.nativeWidget);
    check(native.forceSvg, false); check(calls.length,before);
    stage.removeChild(native);
  }
  f.pictureRenderer('canvas');
  const count = calls.length;
  const inline = picture('data:image/svg+xml;base64,' + btoa(xml));
  await loaded(inline.texture.baseTexture.origSource || inline.texture.baseTexture.source);
  check(calls.length, count);
  const removed = picture('mixed.SvG?removed');
  await loaded(removed.texture.baseTexture.source);
  const request = calls.at(-1);
  stage.removeChild(removed); removed.destroy();
  deliver(request, xml);
  check(Object.keys(PIXI.utils.TextureCache).some(k => k.includes('?removed')), false);
}
