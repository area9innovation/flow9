import js.Browser;
import js.three.CompressedTexture;
import js.three.ObjectLoader;

private typedef ModelFileListener = { loaded : Dynamic -> Void, failed : Dynamic -> Void };
private typedef ModelKey = { type : String, enabled : Bool, key : String };

class FlowThreeFiles {
	// Repeated parsed-model hits shouldn't have to run the browser URL parser again.
	// Keep only short keys, never the resources, and re-resolve after a <base> change.
	static var keys = new js.lib.Map<String, ModelKey>();
	static var keyBase : String;

	// Three's shared transport cache and Flow's parsed-model cache also need the representation
	// type: the same URL can be requested as scene text, a glTF buffer, or a parsed object.
	public static function cacheKey(url : String, type : String) : String {
		var enabled = FlowXhr.httpStarted && FlowXhr.credentialsEnabled;
		var base = Browser.document.baseURI;
		if (base != keyBase) {
			keys.clear();
			keyBase = base;
		}
		var previous = keys.get(url);
		if (previous != null && previous.type == type && previous.enabled == enabled) return previous.key;

		var absolute = try new js.html.URL(url, base).href catch (e : Dynamic) url;
		var key = "\x00flow:" + (enabled ? "include:" : "same-origin:") + type + ":" + absolute;
		if (url != null && url.length <= 512 && key.length <= 512) {
			if (keys.size >= 128) keys.clear();
			keys.set(url, { type: type, enabled: enabled, key: key });
		}
		return key;
	}

	static var pending : Map<String, Array<ModelFileListener>> = new Map();

	static inline function managerAware() : Bool {
		return js.Syntax.code("THREE.FileLoader.prototype.flowManagerAware");
	}

	// Host-supplied Three.js may not implement the Flow manager hook. For those hosts,
	// issue model file requests ourselves. The host still owns parsing, images and scene objects.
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
		var credentials = FlowXhr.httpStarted && FlowXhr.credentialsEnabled;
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
		manager.itemStart(resolved);
		function finish(data : Dynamic, error : Dynamic) {
			if (pending.get(key) != listeners) return;
			pending.remove(key);
			if (error == null) cache.add(key, data);
			notify(listeners, data, error);
		}
		try {
			var xhr = new js.html.XMLHttpRequest();
			xhr.open("GET", resolved, true);
			xhr.withCredentials = credentials;
			xhr.responseType = binary ? ARRAYBUFFER : TEXT;
			xhr.overrideMimeType("text/plain");
			xhr.onload = function(e) {
				if (xhr.status == 200 || xhr.status == 0) finish(xhr.response, null);
				else finish(null, e);
			};
			xhr.onerror = xhr.onabort = function(e) finish(null, e);
			xhr.send();
		} catch (e : Dynamic) { finish(null, e); }
	}

	public static function loadScene(loader : ObjectLoader, url : String, onLoad : Dynamic -> Void) {
		if (managerAware()) {
			loader.load(url, onLoad);
			return;
		}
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
		if (managerAware()) {
			loader.load(url, onLoad, null, onError);
			return;
		}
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

	public static function loadClassicObject(manager : Dynamic, objUrl : String, mtlUrl : String, loaded : Dynamic -> Void) {
		var mtl : Dynamic = js.Syntax.code("new THREE.MTLLoader({0})", manager);
		var obj : Dynamic = js.Syntax.code("new THREE.OBJLoader({0})", manager);
		function withMaterials(materials : Dynamic) {
			materials.preload();
			obj.setMaterials(materials);
			if (managerAware()) obj.load(objUrl, loaded);
			else read(manager, objUrl, false, function(text) loaded(obj.parse(text)), function(error) Browser.console.error(error));
		}
		if (managerAware()) mtl.load(mtlUrl, withMaterials);
		else read(manager, mtlUrl, false, function(text) {
			var base = js.Syntax.code("THREE.LoaderUtils.extractUrlBase({0})", mtlUrl);
			withMaterials(mtl.parse(text, base));
		}, function(error) Browser.console.error(error));
	}

	// The public texture loader takes a single file, which can itself contain cubemap faces.
	public static function loadCompressed(loader : Dynamic, url : String, loaded : Dynamic -> Void) {
		if (managerAware()) {
			loader.load(url, loaded);
			return;
		}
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
