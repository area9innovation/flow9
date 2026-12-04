import js.Browser;
import js.three.ObjectLoader;

private typedef ModelFileListener = { loaded : Dynamic -> Void, failed : Dynamic -> Void };

class FlowThreeFiles {
	// Three's shared transport cache and Flow's parsed-model cache also need the representation
	// type: the same URL can be requested as scene text, a glTF buffer, or a parsed object.
	public static function cacheKey(url : String, type : String) : String {
		var enabled = FlowXhr.httpStarted && FlowXhr.credentialsEnabled;
		var absolute = try new js.html.URL(url, Browser.document.baseURI).href catch (e : Dynamic) url;
		return "\x00flow:" + (enabled ? "include:" : "same-origin:") + type + ":" + absolute;
	}

	static var pending : Map<String, Array<ModelFileListener>> = new Map();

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
		var cached : Dynamic = cache.get(key);
		if (cached != null) {
			manager.itemStart(resolved);
			haxe.Timer.delay(function() { loaded(cached); manager.itemEnd(resolved); }, 0);
			return;
		}
		var listeners = pending.get(key);
		var listener = { loaded: loaded, failed: failed };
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
			if (error == null) {
				cache.add(key, data);
				for (l in listeners) l.loaded(data);
			} else {
				for (l in listeners) l.failed(error);
				manager.itemError(resolved);
			}
			manager.itemEnd(resolved);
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
		if (js.Syntax.code("THREE.FileLoader.prototype.flowManagerAware")) {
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
		if (js.Syntax.code("THREE.FileLoader.prototype.flowManagerAware")) {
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
}
