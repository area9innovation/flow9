// Small, single-level DXT1 and PVRTC4 fixtures. Mark each face so the receiving
// callback can distinguish its own response even when two clients request the same URL.
function compressedBytes(kind, mark, faces = 1) {
  const dds = kind === 'dds', offset = dds ? 128 : 52, block = dds ? 8 : 32;
  const bytes = new ArrayBuffer(offset + faces * block);
  const h = new Uint32Array(bytes, 0, offset / 4);
  if (dds) {
    h[0] = 0x20534444; h[1] = 124; h[2] = 0x81007; h[3] = h[4] = 4;
    h[19] = 32; h[20] = 4; h[21] = 0x31545844; h[27] = 0x1000; h[28] = faces === 6 ? 0xfe00 : 0;
  } else {
    h[0] = 0x03525650; h[2] = 2; h[6] = h[7] = 8; h[8] = h[9] = h[11] = 1; h[10] = faces;
  }
  for (let face = 0; face < faces; face++) new Uint8Array(bytes)[offset + face * block] = mark + face;
  return bytes;
}

async function checkFlowAssets(f) {
  const pageObj = (url, mtl, done) => new THREE.MTLLoader().load(mtl, materials => {
    materials.preload(); new THREE.OBJLoader().setMaterials(materials).load(url, done);
  });
  const objText = name => `o ${name}\nv 0 0 0\nv 1 0 0\nv 0 1 0\nusemtl paint\nf 1 2 3\n`;
  const mtlText = 'newmtl paint\nKd 0.5 0.5 0.5\n';
  const mark = owner => owner === 'flow' ? 17 : 42;
  f.useClassicObj(true);
  for (const kind of ['dds', 'pvr', 'obj']) for (const first of ['flow', 'page']) for (const overlap of [false, true]) {
    const url = `models/${first}-${overlap}.${kind}`, mtl = url + '.mtl';
    const second = first === 'flow' ? 'page' : 'flow';
    const results = [];
    function start(owner) {
      const count = calls.length;
      if (kind === 'obj') {
        const done = obj => results.push([obj.children[0].name, obj.children[0].material.color.r]);
        if (owner === 'flow') f.object(null, url, mtl, done);
        else pageObj(url, mtl, done);
      } else {
        const done = tex => results.push(tex.mipmaps[0].data[0]);
        if (owner === 'flow') f.loadTexture(f.makeTexture(null, url, done, []));
        else new (kind === 'dds' ? THREE.DDSLoader : THREE.PVRLoader)().load(url, done);
      }
      check(calls.length, count + 1);
      const xhr = calls.at(-1);
      check(xhr.withCredentials, owner === 'flow');
      return xhr;
    }
    function startMesh(xhr, owner) {
      const count = calls.length;
      deliver(xhr, `newmtl paint\nKd ${owner === 'flow' ? 1 : 0} 0 0\n`); check(calls.length, count + 1);
      const mesh = calls.at(-1); check(mesh.withCredentials, owner === 'flow');
      return mesh;
    }
    function finish(xhr, owner) {
      if (kind === 'obj') deliver(startMesh(xhr, owner), objText(owner));
      else deliver(xhr, compressedBytes(kind, mark(owner)));
    }
    const a = start(first);
    if (!overlap) finish(a, first);
    const b = start(second);
    if (overlap && kind === 'obj') {
      const firstMesh = startMesh(a, first), secondMesh = startMesh(b, second);
      deliver(firstMesh, objText(first)); deliver(secondMesh, objText(second));
    } else {
      if (overlap) finish(a, first);
      finish(b, second);
    }
    const expected = [first, second].map(owner => kind === 'obj' ? [owner, owner === 'flow' ? 1 : 0] : mark(owner));
    check(JSON.stringify(results), JSON.stringify(expected));
    const count = calls.length;
    let cached;
    const done = value => { cached = kind === 'obj' ? value.children[0].name : value.mipmaps[0].data[0]; };
    if (kind === 'obj') f.object(null, url, mtl, done); else f.loadTexture(f.makeTexture(null, url, done, []));
    check(calls.length, count); check(cached, kind === 'obj' ? 'flow' : mark('flow'));
    f.enable(false);
    if (kind === 'obj') f.object(null, url, mtl, noop); else f.loadTexture(f.makeTexture(null, url, noop, []));
    check(calls.length, count + 1); check(calls.at(-1).withCredentials, false);
    if (kind === 'obj') { deliver(calls.at(-1), mtlText); deliver(calls.at(-1), objText('anonymous')); }
    else deliver(calls.at(-1), compressedBytes(kind, 9));
    f.enable(true);
  }

  // The credential setting can change between construction and explicit texture loading.
  for (const kind of ['dds', 'pvr']) {
    const faceValues = [];
    const tex = f.makeTexture(null, 'models/six.' + kind, result => {
      for (const face of result.image) faceValues.push(face.mipmaps[0].data[0]);
    }, []);
    f.enable(false); f.loadTexture(tex); check(calls.at(-1).withCredentials, false);
    deliver(calls.at(-1), compressedBytes(kind, 5, 6));
    check(JSON.stringify(faceValues), '[5,6,7,8,9,10]');
    f.enable(true);
    const count = calls.length;
    f.loadTexture(f.makeTexture(null, 'models/six.' + kind, noop, []));
    check(calls.length, count + 1); check(calls.at(-1).withCredentials, true);
    deliver(calls.at(-1), compressedBytes(kind, 22, 6));

    const shared = 'models/same-mode.' + kind;
    const completed = [];
    const load = id => f.loadTexture(f.makeTexture(null, shared, () => completed.push(id), []));
    const before = calls.length;
    const cancelFirst = load(1); load(2); cancelFirst();
    check(calls.length, before + 1);
    deliver(calls.at(-1), compressedBytes(kind, 7));
    check(JSON.stringify(completed), '[2]');
    load(3); check(calls.length, before + 1); check(JSON.stringify(completed), '[2,3]');
  }
  // A material and mesh received in different modes cannot be cached as a single-mode model.
  let loaded = 0;
  const mixed = () => f.object(null, 'mixed.obj', 'mixed.mtl', () => loaded++);
  mixed(); const material = calls.at(-1);
  f.enable(false); deliver(material, mtlText); check(calls.at(-1).withCredentials, false);
  deliver(calls.at(-1), objText('mixed')); check(loaded, 1);
  f.enable(true); mixed();
  // Raw MTL bytes may be reused asynchronously from the matching Flow cache.
  await new Promise(resolve => setTimeout(resolve, 10));
  check(loaded, 1); check(calls.at(-1).url, 'mixed.obj'); check(calls.at(-1).withCredentials, true);
  deliver(calls.at(-1), objText('consistent')); check(loaded, 2);
  // Both inputs are part of a parsed OBJ hit. Changing material shouldn't
  // force the next lookup to reconstruct either URL or the serialized key.
  THREE.Cache.enabled = false;
  const object = (color, fresh=false) => {
    const count = calls.length;
    let result;
    f.object(null, 'part.obj', color+'.mtl', value => { result = value; });
    if (fresh) {
      deliver(calls.at(-1), `newmtl paint\nKd ${color} 0 0\n`);
      deliver(calls.at(-1), objText('part'));
    }
    check(calls.length, count + (fresh ? 2 : 0));
    check(result.children[0].material.color.r, color);
    return result;
  };
  const parts = [object(0,true), object(1,true)];
  const original = window.URL;
  let resolutions = 0;
  try {
    window.URL = new Proxy(original,{construct(target,args) { resolutions++; return new target(...args); }});
    for (const color of [0,0,1,0,1]) check(object(color),parts[color]);
    check(resolutions,0);
  } finally { window.URL = original; }
  Object3DHelper.dispose(parts[0]);
  check(object(1),parts[1]);
  object(0,true);
  f.useClassicObj(false);

  // Ordinary textures and the six cube faces use image elements, not the FileLoader transport.
  const url = URL.createObjectURL(new Blob(['<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"/>'], {type:'image/svg+xml'}));
  try {
    const count = calls.length;
    const image = await new Promise(done => f.loadTexture(f.makeTexture(null, url, done, [])));
    check(image.image.width, 1); check(image.image.crossOrigin, 'anonymous');
    const cube = await new Promise(done => f.cube(null, url, url, url, url, url, url, done, []));
    check(cube.image.length, 6); check(cube.image[5].width, 1); check(calls.length, count);
  } finally { URL.revokeObjectURL(url); }
  await checkParsedModels(f);
  checkTexturePreloads(f);
  checkPendingSlots(f);
  checkSharedMaterial(f);
  checkMaterialRelease(f);
  checkMapReplacement(f);
}

function checkPendingSlots(f) {
  THREE.Cache.enabled = false;
  for (const kind of ['dds','pvr']) {
    for (const separate of [false,true]) for (const reverse of [false,true]) {
      for (const action of ['replace','dispose','cancel']) {
        const a = new THREE.MeshStandardMaterial(), b = separate ? new THREE.MeshStandardMaterial() : a;
        const url = `slots/${separate}-${reverse}-${action}.${kind}`, before = calls.length;
        let ready = 0;
        const tex = f.makeTexture(null,url,() => ready++,[]);
        const slots = [[a,'map'],[b,'alphaMap']];
        if (reverse) slots.reverse();
        for (const [m,key] of slots) f.maps[key](m,tex);
        const stop = f.loadTexture(tex);
        const [[out,key],[live,other]] = slots;
        if (action === 'cancel') stop();
        else if (action === 'dispose') Object3DHelper.disposeMaterial(out);
        else f.maps[key](out,new THREE.DataTexture());
        check(calls.length,before+1);
        deliver(calls.at(-1),compressedBytes(kind,17));
        const survives = action === 'replace' || (action === 'dispose' && separate);
        if (ready !== +survives) throw Error(`${kind} ${key} ${action}: wrong pending slot delivery`);
        check(live[other],tex);
        check(tex.mipmaps?.[0]?.data[0],survives ? 17 : undefined);
        Object3DHelper.disposeMaterial(live);
        if (separate) Object3DHelper.disposeMaterial(out);
      }
      // A failed dispatch is gone, but its placeholder is still in both slots.
      for (const action of ['retry','between','dropBoth','noRetry','stop']) {
        const a = new THREE.MeshStandardMaterial(), b = separate ? new THREE.MeshStandardMaterial() : a;
        const url = `retry/${separate}-${reverse}-${action}.${kind}`, before = calls.length;
        let ready = 0;
        const tex = f.makeTexture(null,url,() => ready++,[]);
        if (reverse) f.maps.alphaMap(b,tex);
        f.bindMap(a,tex);
        if (!reverse) f.maps.alphaMap(b,tex);
        const fail = () => {
          const stale = f.loadTexture(tex), xhr = calls.at(-1);
          xhr.status = 404; deliver(xhr,null); check(ready,0);
          return stale;
        };
        const stale = fail();
        if (action === 'between' || action === 'noRetry') f.bindMap(a,new THREE.DataTexture());
        if (action === 'noRetry') {
          Object3DHelper.disposeMaterial(b); stale();
          check(tex.pendingSlots,null); check(calls.length,before+1);
          continue;
        }
        const again = action === 'between' ? fail() : noop;
        const stop = f.loadTexture(tex);
        stale(); again(); // failed attempts must not stop the current request
        if (action === 'stop') stop();
        else if (action !== 'between') f.bindMap(a,new THREE.DataTexture());
        if (action === 'dropBoth') f.maps.alphaMap(b,new THREE.DataTexture());
        check(calls.length,before+(action === 'between' ? 3 : 2));
        deliver(calls.at(-1),compressedBytes(kind,31));
        const survives = action === 'retry' || action === 'between';
        if (ready !== +survives) throw Error(`${kind} ${action}: wrong shared retry delivery`);
        if (survives) { check(b.alphaMap,tex); check(tex.mipmaps[0].data[0],31); }
        else check(tex.mipmaps?.length ?? 0,0);
        Object3DHelper.disposeMaterial(a);
        if (separate) Object3DHelper.disposeMaterial(b);
      }
    }
    // A different passive placeholder shares the request, not the surviving slots.
    const url = 'slots/passive.' + kind, events = [], before = calls.length;
    const make = id => f.makeTexture(null,url,() => events.push(id),[]);
    const owner = make(0); f.loadTexture(owner);
    const live = new THREE.MeshStandardMaterial(), gone = new THREE.MeshStandardMaterial();
    const shared = make(1), passive = make(2);
    f.maps.bumpMap(live,shared,1); f.maps.displacementMap(live,shared,1,0);
    f.maps.bumpMap(live,new THREE.Texture(),1);
    f.bindMap(gone,passive); Object3DHelper.disposeMaterial(gone);
    check(calls.length,before+1); deliver(calls.at(-1),compressedBytes(kind,17));
    check(events.join(','),'1,0'); check(live.displacementMap.mipmaps[0].data[0],17);
    check(passive.mipmaps?.length ?? 0,0);
    Object3DHelper.disposeMaterial(live);
  }
  THREE.Cache.enabled = true;
}

function checkSharedMaterial(f) {
  THREE.Cache.enabled = false;
  const replace = [['material','new THREE.MeshBasicMaterial()']];
  for (const kind of ['dds','pvr']) for (const mode of ['list','parameter','constructor']) {
    const material = new THREE.MeshBasicMaterial(), before = calls.length;
    let ready = 0;
    f.bindMap(material,f.makeTexture(null,`shared/${mode}.${kind}`,() => ready++,[]));
    f.loadTexture(material.map);
    const mesh = params => f.mesh(new THREE.PlaneGeometry(1,1),[material],params);
    const first = mesh([]), second = mesh(mode === 'constructor' ? replace : []);
    if (mode === 'list') f.materials(second,[new THREE.MeshBasicMaterial()]);
    if (mode === 'parameter') f.objectParams(second,replace);
    check(second.material !== material,true); check(calls.length,before+1);
    deliver(calls.at(-1),compressedBytes(kind,17));
    if (ready !== 1) throw Error(`${kind} ${mode}: shared material lost its load`);
    check(first.material.map.mipmaps[0].data[0],17);
    Object3DHelper.dispose(second); Object3DHelper.dispose(first);
  }
  THREE.Cache.enabled = true;
}

function checkMapReplacement(f) {
  THREE.Cache.enabled = false;
  const dispose = Object3DHelper.disposeMaterial;
  for (const [slot,set] of Object.entries(f.maps)) for (const shared of [false,true]) {
    const m = new THREE.MeshStandardMaterial(), t = new THREE.DataTexture(), seen = [];
    t.addEventListener('dispose',() => seen.push(m[slot]));
    set(m,t,1,0); set(m,t,1,0);
    if (shared) (slot === 'map' ? f.maps.alphaMap : f.maps.map)(m,t);
    check(seen.length,0);
    set(m,new THREE.Texture(),1,0);
    check(seen.length,1); check(seen[0],t);
  }
  for (const kind of ['dds','pvr']) for (const [slot,set] of Object.entries(f.maps)) {
    for (const when of ['loaded','last','pending','callback','parameter','materials','object']) {
      const url = `switch/${slot}-${when}.${kind}`, events = [], before = calls.length;
      const one = new THREE.MeshStandardMaterial(), two = new THREE.MeshStandardMaterial();
      const mesh = new THREE.Mesh();
      f.materials(mesh,[one,two]);
      const make = id => f.makeTexture(null,url,() => {
        events.push(id);
        if (id === 2 && when === 'callback') set(one,new THREE.Texture(),1,0);
      },[]);
      const active = make(1);
      set(one,active,1,0); f.loadTexture(active);
      const passive = make(2);
      set(two,passive,1,0); set(two,passive,1,0); // same slot, still subscribed
      if (when === 'pending') set(two,new THREE.Texture(),1,0);
      check(calls.length,before+1);
      deliver(calls.at(-1),compressedBytes(kind,17));
      check(events.join(','),when === 'pending' ? '1' : when === 'callback' ? '2' : '2,1');
      if (when === 'loaded') {
        set(two,passive,1,0);
        set(two,new THREE.DataTexture(new Uint8Array(3),1,1),1,0);
      } else if (when === 'last') dispose(two);
      else if (when === 'parameter') f.materialParams({material:two},[[slot,'null']]);
      else if (when === 'materials') f.materials(mesh,[one]);
      else if (when === 'object') f.objectParams(mesh,[['material','object.material[0]']]);
      const survivor = when === 'callback' ? two : one;
      check(survivor[slot].mipmaps[0].data[0],17);
      if (when === 'loaded') dispose(two);
      if (when === 'last') set(one,new THREE.Texture(),1,0);
      else dispose(survivor);
      if (when === 'pending') dispose(two);
      const next = make(3); f.loadTexture(next);
      if (calls.length !== before+2) throw Error(`${kind} ${slot} ${when}: replacement left a stale claim`);
      deliver(calls.at(-1),compressedBytes(kind,31));
      dispose(two); dispose(one); // stale releases cannot evict the replacement
      check(f.makeTexture(null,url,noop,[]).mipmaps[0].data[0],31);
      Object3DHelper.dispose(next);
    }
  }
  THREE.Cache.enabled = true;
}

function checkMaterialRelease(f) {
  THREE.Cache.enabled = false;
  for (const kind of ['dds', 'pvr']) {
    const url = 'release/map.' + kind;
    let ready = 0;
    function bind() {
      const material = new THREE.MeshBasicMaterial();
      const map = f.makeTexture(null, url, () => ready++, []);
      f.bindMap(material, map);
      f.loadTexture(map);
      return material;
    }
    const before = calls.length;
    // F3DLoadingManager discards the preload handle. The only material is
    // enabled and joins before completion. Don't touch the cache again yet.
    f.loadTexture(f.makeTexture(null, url, () => ready++, []));
    const only = bind();
    check(calls.length,before+1);
    deliver(calls.at(-1),compressedBytes(kind,17));
    check(ready,2); check(only.map.mipmaps[0].data[0],17);
    Object3DHelper.disposeMaterial(only);

    const first = bind();
    if (calls.length !== before+2) throw Error(`${kind}: disposed active material left its preload cached`);
    const second = bind();
    deliver(calls.at(-1),compressedBytes(kind,31));
    check(ready,4); check(first.map.mipmaps[0].data[0],31);
    Object3DHelper.disposeMaterial(first);
    check(second.map.mipmaps[0].data[0],31);
    // The first disposal evicts the entry, not the sibling's mip data.
    const fresh = bind();
    check(calls.length,before+3);
    deliver(calls.at(-1),compressedBytes(kind,42));
    check(ready,5); check(second.map.mipmaps[0].data[0],31);
    Object3DHelper.disposeMaterial(second);
    check(f.makeTexture(null,url,noop,[]).mipmaps[0].data[0],42);
    Object3DHelper.disposeMaterial(fresh);
  }
  THREE.Cache.enabled = true;
}

function checkTexturePreloads(f) {
  THREE.Cache.enabled = false;
  for (const kind of ['dds','pvr']) {
    const events = [], url = 'bound/map.' + kind;
    const make = (id, path=url) => f.makeTexture(null, path, () => events.push(id), []);
    const mark = t => t.mipmaps[0].data[0];
    const before = calls.length;
    const owner = make(0);
    check(calls.length,before); // construction alone neither dispatches nor publishes
    f.loadTexture(owner);
    const xhr = calls.at(-1);
    const early = make(1); // enabled=false: a material binds this result without calling load
    const alias = make(3, './'+url);
    f.enable(false);
    const otherMode = make(4);
    f.enable(true);
    deliver(xhr, compressedBytes(kind,17));
    const late = make(2);
    check(JSON.stringify(events),'[1,0,2]');
    for (const t of [early,owner,late]) {
      check(t.image.width,kind === 'dds' ? 4 : 8); check(mark(t),17);
    }
    check(alias.mipmaps?.length ?? 0,0); check(otherMode.mipmaps?.length ?? 0,0);
    f.loadTexture(early); // later enable must not dispatch or notify again
    check(JSON.stringify(events),'[1,0,2]'); check(calls.length,before+1);
    Object3DHelper.dispose(late);

    events.length = 0;
    const cancelOwner = f.loadTexture(make(0)), active = make(1), passive = make(2);
    const cancelActive = f.loadTexture(active);
    cancelOwner(); cancelActive();
    deliver(calls.at(-1),compressedBytes(kind,18));
    check(JSON.stringify(events),'[2]'); check(mark(passive),18); check(calls.length,before+2);
    Object3DHelper.dispose(passive);

    events.length = 0;
    const cancel = f.loadTexture(make(0)), stale = calls.at(-1);
    cancel(); cancel();
    const retry = make(1);
    f.loadTexture(retry);
    const failed = calls.at(-1);
    failed.status = 404; deliver(failed,null);
    f.loadTexture(retry);
    const live = calls.at(-1), disposed = make(2);
    Object3DHelper.dispose(disposed);
    deliver(stale,compressedBytes(kind,19));
    check(events.length,0);
    const survivor = make(3);
    deliver(live,compressedBytes(kind,20));
    check(JSON.stringify(events),'[3,1]'); check(mark(survivor),20); check(mark(retry),20);
    check(calls.length,before+5);
    Object3DHelper.dispose(retry);
  }
  THREE.Cache.enabled = true;
}

async function checkParsedModels(f) {
  const base = document.createElement('base');
  const originalURL = window.URL;
  let parses = 0;
  function read(url, mark) {
    const before = calls.length;
    let result;
    f.loadTexture(f.makeTexture(null, url, texture => { result = texture; }, []));
    if (mark !== undefined) {
      check(calls.length, before + 1);
      deliver(calls.at(-1), compressedBytes('dds', mark));
    } else check(calls.length, before);
    return result;
  }
  const pixel = texture => texture.mipmaps[0].data[0];
  THREE.Cache.enabled = false; // disposal should now produce a new XHR
  base.href = 'https://first.example.test/models/'; document.head.append(base);
  try {
    const names = Array.from({length:144}, (_,i) => (i%2 ? '/' : '') + `large/${i}.dds`);
    const textures = names.map((name,i) => read(name,i));
    window.URL = new Proxy(originalURL, {construct(target, args) {
      parses++; return new target(...args);
    }});
    for (let pass=0; pass<3; ++pass) names.forEach((name,i) => check(pixel(read(name)),i));
    check(parses, 0); // all 144 models are still live, despite twice as many file/parsed keys

    // Equivalent files, independent mutable placements. Repeating the exact
    // same input still hits the same object, including after sibling disposal.
    const alias = './large/0.dds';
    read(alias,0);
    const left = read(names[0]), right = read(alias);
    right.offset.x = .75;
    check(left.offset.x,0); check(read(alias),right);
    Object3DHelper.dispose(textures[0]);
    check(read(alias),right);
    check(pixel(read(names[0], 200)), 200);
    Object3DHelper.dispose(right);
    check(pixel(read(names[0])),200);
    f.enable(false);
    check(pixel(read(names[0], 201)), 201); check(calls.at(-1).withCredentials, false);
    f.enable(true);
    check(pixel(read(names[0])), 200);
    base.href = 'https://second.example.test/other/';
    check(pixel(read(names[0], 202)), 202); check(pixel(read(names[1], 203)), 203);
    base.href = 'https://first.example.test/models/';
    check(pixel(read(names[0])), 200); check(pixel(read(names[1])), 1);
    const bytes = new TextEncoder().encode(JSON.stringify({asset:{version:'2.0'},scene:0,
      scenes:[{nodes:[0]}],nodes:[{name:'part'}]}));
    for (const kind of ['gltf','scene']) {
      const load = url => new Promise((resolve,reject) => {
        const before = calls.length;
        if (kind === 'gltf') f.gltf(null,url,(_,model)=>resolve(model),reject);
        else f.scene(null,url,resolve);
        if (calls.length > before) deliver(calls.at(-1),kind === 'gltf' ? bytes.slice().buffer : sceneBody('part'));
      });
      const name = 'part.'+kind;
      const a = await load(name), b = await load('./'+name);
      const group = new THREE.Group();
      group.add(a); a.position.x = 1;
      group.add(b); b.position.x = 12;
      check(JSON.stringify(group.children.map(child=>child.position.x)), '[1,12]');
      check(await load(name),a);
      Object3DHelper.dispose(a);
      check(await load('./'+name),b); check(b.position.x,12);
      Object3DHelper.dispose(b);
    }
    ThreeJSStage.loadingManager = null;
    check(pixel(read(names[1], 204)), 204);
    Object3DHelper.dispose(textures[1]); // stale owner can't evict the new manager's entry
    check(pixel(read(names[1])), 204);
  } finally {
    window.URL = originalURL;
    base.remove();
    THREE.Cache.enabled = true;
  }
}
