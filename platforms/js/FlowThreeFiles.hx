import js.Browser;
import js.three.CompressedTexture;
import js.three.ObjectLoader;

private typedef ModelFileListener = { loaded : Dynamic -> Void, failed : Dynamic -> Void };
private typedef ModelKey = { type : String, enabled : Bool, base : String, key : String };

class FlowThreeFiles {
	// Repeated parsed-model hits shouldn't have to run the browser URL parser again.
	// Keep only short keys, never the resources, and re-resolve after a <base> change.
	static var keys : Map<String, ModelKey> = new Map();
	static var keyCount = 0;
	static var bases = Browser.document.getElementsByTagName("base");
	static var httpPage = Browser.location.protocol == "https:" || Browser.location.protocol == "http:";

	// Three's shared transport cache and Flow's parsed-model cache also need the representation
	// type: the same URL can be requested as scene text, a glTF buffer, or a parsed object.
	public static inline function cacheKey(url : String, type : String) : String {
		var enabled = FlowXhr.httpStarted && FlowXhr.credentialsEnabled;
		// Root-relative files on an HTTP page without a <base> keep the same
		// origin through history changes. The collection is live, even before
		// mutation callbacks would run. Avoid serializing baseURI on every hit.
		var previous = keys.get(url);
		return if (previous != null && previous.type == type && previous.enabled == enabled &&
			(previous.base == null ? bases.length == 0 : previous.base == Browser.document.baseURI)) previous.key;
		else makeKey(url, type, enabled, previous == null);
	}

	static function makeKey(url : String, type : String, enabled : Bool, fresh : Bool) : String {
		// Ordinary TextureLoader uses an image element, not the file transport.
		if (type == "texture" && !StringTools.endsWith(url, ".dds") && !StringTools.endsWith(url, ".pvr")) return url;

		var base = Browser.document.baseURI;
		var absolute = try new js.html.URL(url, base).href catch (e : Dynamic) url;
		var key = "\x00flow:" + (enabled ? "include:" : "same-origin:") + type + ":" + absolute;
		if (url != null && url.length <= 512 && key.length <= 512 && base.length <= 512) {
			if (fresh && ++keyCount > 128) {
				keys.clear();
				keyCount = 1;
			}
			if (httpPage && url.charAt(0) == "/" && bases.length == 0) base = null;
			keys.set(url, { type: type, enabled: enabled, base: base, key: key });
		}
		return key;
	}

	static var pending : Map<String, Array<ModelFileListener>> = new Map();

	// Three r119's nested FileLoaders share pending requests by URL alone, even
	// with Cache disabled. Scope just the file transport; use Three's parsers
	// and leave image requests and page-owned loaders alone.
	static function read(manager : Dynamic, url : String, binary : Bool, loaded : Dynamic -> Void, failed : Dynamic -> Void) : Void {
		var resolved : String = manager.resolveURL(url);
		if (StringTools.startsWith(resolved, "data:")) {
			// Preserve FileLoader's data-URI decoder even on browsers without data-URI XHR.
			var loader : Dynamic = js.Syntax.code("new THREE.FileLoader({0})", manager);
			loader.setResponseType(binary ? "arraybuffer" : "text");
			loader.load(url, loaded, null, failed);
			return;
		}
		var key = cacheKey(resolved, binary ? "arraybuffer" : "text");
		var cache : Dynamic = js.Syntax.code("THREE.Cache");
		var listener = { loaded: loaded, failed: failed };
		function notify(waiters : Array<ModelFileListener>, data : Dynamic, error : Dynamic) {
			var bad = error != null;
			for (waiter in waiters) {
				try {
					if (error == null) waiter.loaded(data) else waiter.failed(error);
				} catch (e : Dynamic) {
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
		var listeners = pending.get(key);
		if (listeners != null) {
			listeners.push(listener);
			return;
		}
		listeners = [listener];
		pending.set(key, listeners);
		function finish(data : Dynamic, error : Dynamic) {
			if (pending.get(key) != listeners) return;
			pending.remove(key);
			if (error == null) cache.add(key, data);
			notify(listeners, data, error);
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

	public static function loadGltf(loader : Dynamic, url : String, onLoad : Dynamic -> Void, onError : Dynamic -> Void) {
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
		}, failed);
	}

	public static function loadObject(manager : Dynamic, objUrl : String, mtlUrl : String, loaded : Dynamic -> Void,
		mtl : Dynamic, obj : Dynamic, ?bridge : Dynamic) {
		function failed(error : Dynamic) Browser.console.error(error);
		read(manager, mtlUrl, false, function(text) {
			var base = js.Syntax.code("THREE.LoaderUtils.extractUrlBase({0})", mtlUrl);
			var materials = mtl.parse(text, base);
			if (bridge == null) {
				materials.preload();
				obj.setMaterials(materials);
			} else obj.addMaterials(bridge.addMaterialsFromMtlLoader(materials));
			read(manager, objUrl, bridge != null, function(data) loaded(obj.parse(data)), failed);
		}, failed);
	}

	// The public texture loader takes a single file, which can itself contain cubemap faces.
	public static function loadCompressed(loader : Dynamic, url : String, loaded : Dynamic -> Void) {
		read(loader.manager, url, true, function(bytes) {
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
			loaded(texture);
		}, function(error) Browser.console.error(error));
	}
}
