import js.Browser;
import js.three.CompressedTexture;
import js.three.ObjectLoader;
import js.three.Texture;

private typedef ModelFileListener = { loaded : Dynamic -> Void, failed : Dynamic -> Void };
private typedef TextureLoad = { entry : ParsedModel, subscribers : Array<TextureBinding>, ?abort : Void -> Void };
private typedef TextureBinding = {
	id : String, texture : Dynamic, loaded : Texture -> Void, cancel : Void -> Void, passive : Bool
};

// The returned scene or texture keeps just the token, not a reference to
// the entry or its index. Its identity distinguishes reloads of the same URL.
typedef ParsedModel = {
	url : String, material : String, base : String, location : String, source : String, index : ParsedIndex,
	token : { id : String }, value : Dynamic, boundMaps : Int
};

// Mesh and material are independent dimensions. Create a material table only
// when the first pair is published; drop it when the last pair is evicted.
class ParsedIndex extends haxe.ds.StringMap<ParsedModel> {
	public final pairs = new Map<String, js.lib.Map<String, ParsedModel>>();
	// A shortcut only for live compressed dispatches in this mode. The
	// manager's full key still distinguishes overlapping base contexts.
	public var loading : Map<String, ParsedModel>;

	public inline function find(url : String, material : String) : ParsedModel {
		return if (material == null) get(url) else {
			var variants = pairs.get(url);
			variants == null ? null : variants.get(material);
		};
	}

	public function add(entry : ParsedModel) {
		if (entry.material == null) set(entry.url, entry);
		else {
			var variants = pairs.get(entry.url);
			if (variants == null) {
				variants = new js.lib.Map();
				pairs.set(entry.url, variants);
			}
			variants.set(entry.material, entry);
		}
	}

	public function discard(entry : ParsedModel) {
		if (find(entry.url, entry.material) != entry) return;
		if (entry.material == null) remove(entry.url);
		else {
			var variants = pairs.get(entry.url);
			variants.delete(entry.material);
			if (variants.size == 0) pairs.remove(entry.url);
		}
	}
}

class ParsedCache extends haxe.ds.StringMap<ParsedModel> {
	public final include : haxe.DynamicAccess<ParsedIndex> = {};
	public final anonymous : haxe.DynamicAccess<ParsedIndex> = {};
	public final loadingTextures = new Map<String, TextureLoad>();
}

class FlowThreeFiles {
	static var bases = Browser.document.getElementsByTagName("base");
	static var httpPage = Browser.location.protocol == "https:" || Browser.location.protocol == "http:";

	static function resolve(url : String, base : String) : String {
		return try new js.html.URL(url, base).href catch (e : Dynamic) url;
	}

	static inline function resolvedKey(absolute : String, type : String, enabled : Bool) : String {
		return "\x00flow:" + (enabled ? "include:" : "same-origin:") + type + ":" + absolute;
	}

	static inline function withSpelling(url : String, resolved : String) : String {
		return url.length + ":" + url + resolved;
	}

	static inline function sameBase(entry : ParsedModel) : Bool {
		return entry.base == null ? bases.length == 0 : entry.base == Browser.document.baseURI;
	}

	// Unlike the file bytes, parsed models are mutable. Keep the caller's
	// spelling and both parts of an OBJ/material pair in the lookup.
	public static inline function lookup(cache : ParsedCache, url : String, type : String, ?material : String) : ParsedModel {
		var enabled = FlowXhr.httpStarted && FlowXhr.credentialsEnabled;
		var index = (enabled ? cache.include : cache.anonymous)[type];
		var previous = index == null ? null : index.find(url, material);
		return if (previous != null && RenderSupport3D.LOADING_CACHE_ENABLED && sameBase(previous) &&
			(type != "obj2" || previous.location == null || previous.location == Browser.location.href)) previous;
		else makeKey(cache, url, type, material, enabled);
	}

	static function makeKey(cache : ParsedCache, url : String, type : String, material : String, enabled : Bool) : ParsedModel {
		var indexes = enabled ? cache.include : cache.anonymous;
		var index = indexes[type];
		if (index == null) indexes[type] = index = new ParsedIndex();
		if (index.loading != null && RenderSupport3D.LOADING_CACHE_ENABLED) {
			var active = index.loading.get(url);
			if (active != null && sameBase(active)) return active;
		}
		// Ordinary TextureLoader uses an image element, not the file transport.
		var image = type == "texture" && !StringTools.endsWith(url, ".dds") && !StringTools.endsWith(url, ".pvr");
		var base = Browser.document.baseURI;
		// OBJLoader2 resolves the mesh against the page location, even with
		// a <base> element. The material still uses the document base.
		var location = type == "obj2" ? Browser.location.href : null;
		var absolute = image ? url : (location == null ? resolve(url, base) : new js.html.URL(url, location).href);
		var id = image ? url : withSpelling(url, resolvedKey(absolute, type, enabled));
		if (material != null) id = haxe.Json.stringify([id, material, resolvedKey(resolve(material, base), "mtl", enabled)]);
		// Root-relative HTTP URLs only need to check the live <base> collection.
		if (httpPage && url.charAt(0) == "/") {
			location = null;
			if ((material == null || material.charAt(0) == "/") && bases.length == 0) base = null;
		}
		var entry = RenderSupport3D.LOADING_CACHE_ENABLED ? cache.get(id) : null;
		if (entry == null) return {
			url: url, material: material, base: base, location: location, source: absolute,
			index: index, token: {id: id}, value: null, boundMaps: 0
		};
		// The base changed but the same input still resolves to this model.
		entry.index.discard(entry);
		entry.base = base;
		entry.location = location;
		entry.index = index;
		index.add(entry);
		return entry;
	}

	// Revalidate the construction-time key at explicit dispatch. A sibling
	// may already have completed, or the base or credentials may have changed.
	public static function textureRequest(cache : ParsedCache, entry : ParsedModel) : ParsedModel {
		var indexes = FlowXhr.httpStarted && FlowXhr.credentialsEnabled ? cache.include : cache.anonymous;
		if (RenderSupport3D.LOADING_CACHE_ENABLED && entry.index == indexes["texture"] && sameBase(entry)) {
			var current = cache.get(entry.token.id);
			return current != null ? current : entry;
		}
		return lookup(cache, entry.url, "texture");
	}

	public static function store(cache : ParsedCache, entry : ParsedModel, value : Dynamic) {
		var old = cache.get(entry.token.id);
		if (old != null && old != entry) {
			old.index.discard(old);
			old.value = null;
		}
		value.cacheId = entry.token;
		entry.value = value;
		cache.set(entry.token.id, entry);
		entry.index.add(entry);
	}

	public static inline function bindMap(entry : ParsedModel, target : Dynamic) {
		target.cacheId = entry.token;
		entry.boundMaps++;
	}

	public static function evict(object : Dynamic, boundOnly : Bool = false) {
		var token : { id : String } = object.cacheId;
		if (token == null) return;
		var manager = ThreeJSStage.loadingManager;
		var cache : ParsedCache = untyped manager == null ? null : manager.cache;
		// A replaced manager or a later load can own the same resolved URL.
		var current = cache == null ? null : cache.get(token.id);
		// Replacing a map only relinquishes a counted binding. Keep the
		// existing cache lifetime for uncounted hits and ordinary images.
		if (boundOnly && (current == null || current.boundMaps == 0)) return;
		// A later hit on the cached texture isn't one of the distinct maps
		// counted at delivery, so it cannot release a sibling's claim.
		if (current != null && current.value == object && current.boundMaps > 0) return;
		object.cacheId = null;
		if (current == null || current.token != token) return;
		// The preload itself may have no retained handle. Distinct material
		// placeholders release the shared entry when the last one goes away.
		if (current.boundMaps > 0 && --current.boundMaps > 0) return;
		cache.remove(token.id);
		current.index.discard(current);
		current.value = null;
	}

	static var pending : Map<String, Array<ModelFileListener>> = new Map();

	// Three r119's nested FileLoaders share pending requests by URL alone, even
	// with Cache disabled. Scope just the file transport; use Three's parsers
	// and leave image requests and page-owned loaders alone.
	static function read(manager : Dynamic, url : String, binary : Bool, loaded : Dynamic -> Void, failed : Dynamic -> Void, ?prepared : ParsedModel, ?texture : TextureLoad) : Void {
		var resolved : String = manager.resolveURL(url);
		if (StringTools.startsWith(resolved, "data:")) {
			// Preserve FileLoader's data-URI decoder even on browsers without data-URI XHR.
			var loader : Dynamic = js.Syntax.code("new THREE.FileLoader({0})", manager);
			loader.setResponseType(binary ? "arraybuffer" : "text");
			loader.load(url, loaded, null, failed);
			return;
		}
		// A manager URL modifier or a base change can invalidate the prepared URL.
		var absolute = prepared != null && resolved == prepared.url && sameBase(prepared)
			? prepared.source : resolve(resolved, Browser.document.baseURI);
		var key = resolvedKey(absolute, binary ? "arraybuffer" : "text", FlowXhr.httpStarted && FlowXhr.credentialsEnabled);
		// DDS/PVR mipmaps are writable views onto the response buffer.
		if (texture != null) key = withSpelling(url, key);
		var cache : Dynamic = js.Syntax.code("THREE.Cache");
		var listener = { loaded: loaded, failed: failed };
		function notify(waiters : Array<ModelFileListener>, data : Dynamic, error : Dynamic) {
			var bad = error != null;
			for (waiter in waiters) {
				try {
					if (error == null) waiter.loaded(data) else waiter.failed(error);
				} catch (e : Dynamic) {
					if (texture != null && cache.get(key) == data) cache.remove(key);
					bad = true;
					Browser.console.error(e);
				}
			}
			if (bad) manager.itemError(resolved);
			manager.itemEnd(resolved);
		}
		var cached : Dynamic = cache.get(key);
		if (cached != null) {
			manager.itemStart(resolved);
			haxe.Timer.delay(function() notify([listener], cached, null), 0);
			return;
		}
		// Compressed textures already coalesce per loading manager, including
		// callers which only subscribe and never invoke load3DTexture.
		var listeners = texture == null ? pending.get(key) : null;
		if (listeners != null) {
			listeners.push(listener);
			return;
		}
		listeners = [listener];
		if (texture == null) pending.set(key, listeners);
		function finish(data : Dynamic, error : Dynamic) {
			if (listeners == null) return;
			if (texture == null) {
				if (pending.get(key) != listeners) return;
				pending.remove(key);
			} else texture.abort = null;
			var waiters = listeners;
			listeners = null;
			if (error == null) cache.add(key, data);
			notify(waiters, data, error);
		}
		try {
			var xhr = new js.html.XMLHttpRequest();
			xhr.open("GET", resolved, true);
			FlowXhr.applyCredentials(xhr);
			xhr.responseType = binary ? ARRAYBUFFER : TEXT;
			xhr.overrideMimeType("text/plain");
			xhr.onload = function(e) {
				if (xhr.status == 200 || xhr.status == 0) finish(xhr.response, null);
				else finish(null, e);
			};
			xhr.onerror = xhr.onabort = function(e) finish(null, e);
			if (texture != null) {
				xhr.ontimeout = xhr.onerror;
				texture.abort = function() {
					listeners = null;
					xhr.abort();
					manager.itemEnd(resolved);
				};
			}
			xhr.send();
		} catch (e : Dynamic) {
			manager.itemStart(resolved);
			finish(null, e);
			return;
		}
		// As in FileLoader, the manager's onStart may run application code.
		manager.itemStart(resolved);
	}

	public static function loadScene(loader : ObjectLoader, url : String, onLoad : Dynamic -> Void) {
		untyped loader.setResourcePath(js.Syntax.code("THREE.LoaderUtils.extractUrlBase({0})", url));
		read(loader.manager, url, false, function(text) {
			var json : Dynamic = try haxe.Json.parse(text) catch (e : Dynamic) null;
			if (json == null || json.metadata == null || json.metadata.type == null || json.metadata.type.toLowerCase() == 'geometry') {
				Browser.console.error("Invalid Three.js object metadata");
				return;
			}
			loader.parse(json, onLoad);
		}, function(error) Browser.console.error(error));
	}

	public static function loadGltf(loader : Dynamic, entry : ParsedModel, onLoad : Dynamic -> Void, onError : Dynamic -> Void) {
		var url = entry.url;
		var manager = loader.manager;
		// Install on this parser only. Embedded GLB buffers still go through Three's GLB parser.
		loader.register(function(parser : Dynamic) {
			parser.fileLoader.load = function(path : String, done : Dynamic, progress : Dynamic, fail : Dynamic) {
				read(manager, path, true, done, fail);
			};
			return { name: "FlowModelFiles" };
		});
		// As in GLTFLoader.load, keep the manager active until dependent files are parsed.
		manager.itemStart(url);
		function failed(error : Dynamic) {
			onError(error);
			manager.itemError(url);
			manager.itemEnd(url);
		}
		read(manager, url, true, function(bytes) {
			var base = js.Syntax.code("THREE.LoaderUtils.extractUrlBase({0})", url);
			try loader.parse(bytes, base, function(model) { onLoad(model); manager.itemEnd(url); }, failed)
			catch (e : Dynamic) failed(e);
		}, failed, entry);
	}

	public static function loadObject(manager : Dynamic, entry : ParsedModel, loaded : Dynamic -> Bool -> Void,
		mtl : Dynamic, obj : Dynamic, ?bridge : Dynamic) {
		function failed(error : Dynamic) Browser.console.error(error);
		// Imports and material loading can run across a navigation. Only cache
		// the pair if both requests used the context recorded at lookup.
		var consistent = sameBase(entry);
		var mtlUrl = entry.material;
		read(manager, mtlUrl, false, function(text) {
			var base = js.Syntax.code("THREE.LoaderUtils.extractUrlBase({0})", mtlUrl);
			var materials = mtl.parse(text, base);
			if (bridge == null) {
				materials.preload();
				obj.setMaterials(materials);
			} else obj.addMaterials(bridge.addMaterialsFromMtlLoader(materials));
			var source = bridge == null ? entry.url : entry.source;
			if (bridge == null) consistent = consistent && sameBase(entry);
			else if (entry.location != null && entry.location != Browser.location.href) {
				source = new js.html.URL(entry.url, Browser.location.href).href;
				consistent = consistent && source == entry.source;
			}
			read(manager, source, bridge != null, function(data) loaded(obj.parse(data), consistent), failed);
		}, failed);
	}

	static function retire(pending : Map<String, TextureLoad>, load : TextureLoad) {
		var entry = load.entry;
		pending.remove(entry.token.id);
		if (entry.index.loading.get(entry.url) == entry) entry.index.loading.remove(entry.url);
		load.entry = null;
	}

	// A disabled material may consume an existing dispatch, but must never
	// start one. Keep a separate placeholder and cancellation per binding.
	public static function loadCompressed(manager : Dynamic, entry : ParsedModel, texture : Dynamic, loaded : Texture -> Void, start : Bool) {
		var cache : ParsedCache = manager.cache;
		var id = entry.token.id;
		var pending = cache.loadingTextures;
		var load = pending.get(id);
		if (load == null && !start) return;
		var first = load == null;
		if (first) {
			load = { entry: entry, subscribers: [] };
			pending.set(id, load);
			if (entry.index.loading == null) entry.index.loading = new Map();
			entry.index.loading.set(entry.url, entry);
		}
		var binding : TextureBinding = { id: id, texture: texture, loaded: loaded, cancel: null, passive: !start };
		binding.cancel = function() {
			var target = binding.texture;
			if (target == null) return;
			detach(binding);
			if (pending.get(id) != load) {
				// A preceding callback cancelled this binding during delivery.
				evict(target);
				return;
			}
			load.subscribers.remove(binding);
			if (load.subscribers.length == 0) {
				retire(pending, load);
				var abort = load.abort;
				load.abort = null;
				if (abort != null) abort();
			}
		};
		texture.pendingLoad = binding;
		texture.addEventListener("dispose", binding.cancel);
		load.subscribers.push(binding);
		if (!first) return;
		function finish(value : Texture) {
			if (pending.get(id) != load) return;
			retire(pending, load);
			var subscribers = load.subscribers;
			load.subscribers = null;
			if (value != null && RenderSupport3D.LOADING_CACHE_ENABLED) {
				untyped value.loaded = true;
				// A retry may reuse the validated URL, never a past release token.
				entry.token = {id: id};
				store(cache, entry, value);
				// Reserve all actual owners before invoking reentrant application
				// callbacks. Whether a binding also called load is immaterial.
				entry.boundMaps = 0;
				for (s in subscribers) if (s.texture.parent != null) bindMap(entry, s.texture);
			}
			// As with the original loaded event, notify bindings before the
			// preloader. A callback may cancel a later binding or start a retry.
			var owner = subscribers[0];
			if (subscribers.length > 1) subscribers.push(subscribers.shift());
			for (s in subscribers) {
				var target = s.texture;
				if (target == null) continue;
				var callback = s.loaded;
				detach(s);
				if (value == null) continue;
				target.load = null;
				if (entry.boundMaps == 0 && (s == owner || s.passive)) target.cacheId = untyped value.cacheId;
				try callback(value) catch (e : Dynamic) Browser.console.error(e);
			}
		}
		function failed(error : Dynamic) {
			finish(null);
			Browser.console.error(error);
		}
		try {
			var loader : Dynamic = StringTools.endsWith(entry.url, ".dds") ? js.Syntax.code("new THREE.DDSLoader({0})", manager)
				: js.Syntax.code("new THREE.PVRLoader({0})", manager);
			read(manager, entry.url, true, function(bytes) {
				if (pending.get(id) != load) return;
				var result = try parseCompressed(loader, bytes) catch (e : Dynamic) {
					finish(null);
					throw e;
				};
				finish(result);
			}, failed, entry, load);
		} catch (e : Dynamic) failed(e);
	}

	static inline function detach(binding : TextureBinding) {
		binding.texture.pendingLoad = null;
		binding.texture.removeEventListener("dispose", binding.cancel);
		binding.texture = null;
		binding.loaded = null;
	}

	// The public texture loader takes a single file, which can itself contain cubemap faces.
	static function parseCompressed(loader : Dynamic, bytes : Dynamic) : Texture {
		var data = loader.parse(bytes, true);
		var texture : Dynamic = new CompressedTexture();
		texture.image = [];
		if (data.isCubemap) {
			var levels : Int = data.mipmapCount;
			var mipmaps : Array<Dynamic> = data.mipmaps;
			for (face in 0...Std.int(mipmaps.length / levels)) {
				texture.image.push({width: data.width, height: data.height, format: data.format,
					mipmaps: mipmaps.slice(face * levels, (face + 1) * levels)});
			}
		} else {
			texture.image.width = data.width;
			texture.image.height = data.height;
			texture.mipmaps = data.mipmaps;
		}
		if (data.mipmapCount == 1) texture.minFilter = js.Syntax.code("THREE.LinearFilter");
		texture.format = data.format;
		texture.needsUpdate = true;
		return texture;
	}
}
