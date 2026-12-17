import js.Browser;

import pixi.core.display.Bounds;
import pixi.core.display.DisplayObject.DestroyOptions;
import haxe.extern.EitherType;
import pixi.core.math.shapes.Rectangle;
import pixi.core.sprites.Sprite;
import pixi.core.textures.Texture;
import pixi.core.textures.BaseTexture;
import pixi.core.utils.Utils;

import StringTools;
import js.html.Uint8Array;
import js.html.URL;

using DisplayObjectHelper;
using RequestQueue;

private typedef SvgInspection = { timingUrl : String, start : Float, pending : Int, entry : js.html.PerformanceEntry };
private typedef SvgFreshness = { wall : Float, monotonic : Float, date : Float, lifetime : Float, size : Float };

class FlowSprite extends Sprite {
	private var scrollRect : FlowGraphics;
	private var _visible : Bool = true;
	private var clipVisible : Bool = false;
	private var transformChanged : Bool = true;

	private var url : String = "";
	private var svgImageUrl : String;
	private var pictureBlob : String;
	private var headers : Array<Array<String>> = [];
	public var loaded : Bool = false;
	public var failed : Bool = false;
	private var visibilityChanged : Bool = true;
	private var widgetBoundsChanged : Bool = false;
	private var updateParent : Bool = false;
	private var cache : Bool = false;
	private var metricsFn : Float -> Float -> Void;
	private var errorFn : String -> Void;
	private var onlyDownload : Bool = false;
	private var altText : String = "";
	private var retries : Int = 0;

	private var localBounds = new Bounds();
	private var widgetBounds = new Bounds();
	private var _bounds = new Bounds();
	public var filterPadding = 0.0;

	public var nativeWidget : Dynamic;
	public var accessWidget : AccessWidget;
	public var tagName : String;
	public var className : String;

	public var isEmpty : Bool = true;
	public var isCanvas : Bool = false;
	public var isSvg : Bool = false;
	public var forceSvg : Bool = false;
	public var isNativeWidget : Bool = false;
	public var keepNativeWidget : Bool = false;
	public var keepNativeWidgetChildren : Bool = false;
	public var useCrossOrigin : Bool = false;
	private var disposed : Bool = false;
	private var generation = 0;
	private var pendingTexture : js.html.XMLHttpRequest;
	private var cancelInspection : Void -> Void;
	private var pendingFrame : Void -> Void;
	private var pendingDelivery : Void -> Void;
	private var usesTexture = false;
	private var detached = false;
	private var spriteHooksInstalled = false;

	private static inline var MAX_CHACHED_IMAGES : Int = 50;
	// Allow more short immutable keys without increasing the previous maximum
	// combined URL length (128 entries of up to 1024 UTF-16 code units each).
	private static inline var MAX_SVG_INSPECTIONS : Int = 256;
	private static inline var MAX_SVG_KEY_UNITS : Int = 128 * 1024;
	private static var svgKeyUnits = 0;
	private static var cachedImagesUrls : Map<String, Int> = new Map<String, Int>();
	private static var requestQueue = new RequestQueue();
	// Only an explicit immutable response promises stable bytes during freshness.
	// A public URL can otherwise be reloaded by the page and already decoded again.
	private static var plainSvgs = new js.lib.Map<String, SvgFreshness>();
	private static var inspecting = new js.lib.Map<String, SvgInspection>();
	private static var inspectionObserver : js.html.PerformanceObserver;
	private static var svgCredentialVersion = 0;
	public static var ORPHANED_IMAGES_FIX_ENABLED = Util.getParameter("orphaned_images_fix_enabled") != "0";

	public function new(url : String, cache : Bool, metricsFn : Float -> Float -> Void, errorFn : String -> Void, onlyDownload : Bool, altText : String, headers : Array<Array<String>>) {
		super();

		visible = false;
		interactiveChildren = false;

		this.url = url;
		this.headers = headers;
		this.cache = cache;
		this.metricsFn = metricsFn;
		this.errorFn = errorFn;
		this.onlyDownload = onlyDownload;
		this.altText = altText;

		if (StringTools.endsWith(url, ".swf")) {
			url = StringTools.replace(url, ".swf", ".png");
		};

		usesTexture = !this.isHTMLRenderer();
		if (usesTexture || headers.length != 0) on("removed", onPictureRemoved);
		if (usesTexture) once("added", loadTexture);
		else this.initNativeWidget("img");
	}

	private static function clearUrlTextureCache(url : String) : Void {
		cachedImagesUrls.remove(url);
		var texture = Texture.removeFromCache(url);
		var baseTexture = untyped BaseTexture.removeFromCache(url);
		// Pixi also indexes a rasterized SVG by the generated canvas ID.
		if (baseTexture != null && baseTexture.source != null && baseTexture.source._pixiId != null) {
			untyped BaseTexture.removeFromCache(baseTexture.source._pixiId);
		}

		untyped __js__("delete this.baseTexture");
		untyped __js__("delete this.texture");
	}

	private static function pushTextureToCache(texture : Texture) : Void {
		if (texture != null && texture.baseTexture != null && texture.baseTexture.imageUrl != null) {
			var url = texture.baseTexture.imageUrl;

			if (url != null) {
				if (cachedImagesUrls.exists(url)) {
					cachedImagesUrls.set(url, cachedImagesUrls[url] + 1);
				} else {
					cachedImagesUrls.set(url, 1);

					var cachedImagesKeys = cachedImagesUrls.keys();
					var cachedImagesCount = Lambda.count(cachedImagesUrls);
					while (cachedImagesCount > MAX_CHACHED_IMAGES) {
						clearUrlTextureCache(cachedImagesKeys.next());
						cachedImagesCount--;
					}
				}
			}
		}
	}

	private static function removeTextureFromCache(texture : Texture) : Bool {
		if (texture != null && texture.baseTexture != null && texture.baseTexture.imageUrl != null) {
			var url = texture.baseTexture.imageUrl;

			if (url != null) {
				if (cachedImagesUrls.exists(url) && cachedImagesUrls.get(url) > 1) {
					cachedImagesUrls.set(url, cachedImagesUrls[url] - 1);

					return cachedImagesUrls.get(url) == 0;
				} else {
					clearUrlTextureCache(url);

					return true;
				}
			}
		}

		return false;
	}

	private static function bitmapFormat(type : String) : Bool {
		return type != null && ~/^(apng|avif|bmp|gif|ico|jfif|jpe?g|jxl|png|tiff?|webp)$/i.match(type);
	}

	// Pixi checks the whole URL, including its fragment, when selecting its SVG dimension
	// loader. Data URIs that Pixi can decompose are decoded inline instead of using XHR.
	private static inline function pixiUsesSvgXhr(source : String) : Bool {
		return untyped Utils.getUrlFileExtension(source) == "svg" && Utils.decomposeDataUri(source) == null;
	}

	// Parsing query hints allocates an anchor even for ordinary bitmap URLs. Only
	// memoize the URL classification, never an inspection or its response, here.
	private static var svgHints = new js.lib.Map<String, Bool>();
	private static var hintBase : String;
	private static function shouldInspectSvg(source : String) : Bool {
		if (source.length > 1024 || source.indexOf("?") < 0 || source.indexOf("#") >= 0) return hasSvgHint(source);
		var base = Browser.document.baseURI;
		if (hintBase != base) {
			svgHints.clear();
			hintBase = base;
		}
		if (svgHints.has(source)) return svgHints.get(source);
		var result = hasSvgHint(source);
		if (svgHints.size >= MAX_CHACHED_IMAGES) evict(svgHints);
		svgHints.set(source, result);
		return result;
	}

	// Prefer expired entries. Otherwise use random replacement: unlike FIFO it
	// tolerates cyclic scans over capacity, without pinning the first URLs seen.
	private static function evict<T>(entries : js.lib.Map<String, T>, ?expired : T -> Bool) : Int {
		var index = Std.random(entries.size);
		var victim : String = null;
		var keys = entries.keys();
		for (i in 0...entries.size) {
			var key = keys.next().value;
			if (expired != null && expired(entries.get(key))) {
				victim = key;
				break;
			}
			if (i == index) victim = key;
		}
		entries.delete(victim);
		return victim.length;
	}

	private static function hasSvgHint(source : String) : Bool {
		// Pixi handles bare inline data itself. Separate a view (or the legacy
		// #picture.svg marker) from the payload before Pixi tries to decode it.
		if (~/^\s*data:/i.match(source)) {
			return source.indexOf("#") >= 0 && ~/^\s*data:image\/svg\+xml[;,]/i.match(source);
		}
		var query = source.indexOf("?");
		var hash = source.indexOf("#");
		if (query >= 0 && (hash < 0 || query < hash)) {
			// A script extension says nothing about the image. Honor an explicit SVG
			// filename or format, but leave ordinary ID-only picture URLs to the browser.
			var anchor = Browser.document.createAnchorElement();
			anchor.href = source;
			var pathType : String = untyped Utils.getUrlFileExtension(anchor.pathname);
			if (pathType == "svg") return true;
			if (bitmapFormat(pathType)) return false;
			var bitmapHint = false;
			for (param in anchor.search.substr(1).split("&")) {
				var value = param.substr(param.indexOf("=") + 1);
				value = try untyped decodeURIComponent(value) catch (e : Dynamic) value;
				var type : String = untyped Utils.getUrlFileExtension(value);
				if (type == null) type = value.toLowerCase();
				if (StringTools.startsWith(type, "image/")) type = type.substr(6);
				if (type == "svg" || type == "svg+xml") return true;
				if (bitmapFormat(type)) bitmapHint = true;
			}
			if (bitmapHint || hash < 0 || hash == source.length - 1) return false;
			// A requested SVG view can require preprocessing for snapshots. Don't start
			// a cross-origin read based only on an ambiguous named fragment.
			return StringTools.startsWith(source.substr(hash + 1), "svgView(") || Util.determineCrossOrigin(source) == "";
		}
		return untyped Utils.getUrlFileExtension(source) == "svg";
	}

	private static function imageMime(xhr : js.html.XMLHttpRequest) : String {
		var type = xhr.getResponseHeader("Content-Type");
		return type == null ? "" : StringTools.trim(type.split(";")[0]).toLowerCase();
	}

	private static function isSvgResponse(xhr : js.html.XMLHttpRequest) : Bool {
		var mime = imageMime(xhr);
		if (mime == "image/svg+xml") return true;
		if (StringTools.startsWith(mime, "image/")) return false;
		return hasSvgRoot(xhr.responseText);
	}

	private static function hasSvgRoot(text : String) : Bool {
		// Some endpoints return generic XML or text. Only accept an SVG document root.
		if (!~/^\s*</.match(text)) return false;
		var root = new js.html.DOMParser().parseFromString(text, IMAGE_SVG_XML).documentElement;
		return root != null && root.localName == "svg" && root.namespaceURI == "http://www.w3.org/2000/svg";
	}

	private function svgDataUrl(text : String) : String {
		if (text.indexOf("data:img/") >= 0) {
			text = ~/(\s(?:xlink:)?href\s*=\s*["'])data:img\//gi.replace(text, "$1data:image/");
		}
		var hash = url.indexOf("#");
		// Keep the view selector, without letting Pixi read a dot in it as a new file extension.
		var fragment = hash < 0 ? "" : StringTools.replace(url.substr(hash), ".", "%2E");
		return "data:image/svg+xml;utf8," + untyped encodeURIComponent(text) + fragment;
	}

	private function onPictureRemoved() : Void {
		// FlowContainer reorders a live child with removeChild + addChildAt.
		// Preserve its in-flight request, decoder and URL through a synchronous move.
		detached = true;
		var current = generation;
		once("added", function() {
			detached = false;
			var deliver = pendingDelivery;
			pendingDelivery = null;
			if (current != generation) resumePicture();
			else if (deliver != null) deliver();
		});
		js.lib.Promise.resolve(null).then(function(_) {
			if (detached && current == generation && !isDestroyed()) retirePicture();
		});
	}

	private function resumePicture() : Void {
		if (isDestroyed()) return;
		retries = 0;
		failed = false;
		if (usesTexture) loadTexture();
		else if (nativeWidget == null) this.initNativeWidget("img");
		else {
			forceSvg = Platform.isChrome && shouldInspectSvg(url);
			loadQueuedPicture();
		}
	}

	private function retirePicture() : Void {
		generation++;
		pendingDelivery = null;
		if (pendingTexture != null) {
			pendingTexture.onload = pendingTexture.onerror = null;
			if (untyped pendingTexture.abort != null) pendingTexture.abort();
			pendingTexture = null;
		}
		if (pendingFrame != null) {
			RenderSupport.off("drawframe", pendingFrame);
			pendingFrame = null;
		}
		if (usesTexture) {
			detachTexture();
			if (removeTextureFromCache(texture) && !loaded) {
				var source : Dynamic = texture.baseTexture.source;
				if (source != null) source.onload = source.onerror = null;
				texture.baseTexture.destroy();
			}
			texture = Texture.EMPTY;
		} else {
			if (nativeWidget != null) {
				nativeWidget.onload = nativeWidget.onerror = null;
				nativeWidget.removeAttribute("src");
			}
			releasePictureBlob();
		}
		svgImageUrl = null;
		loaded = false;
	}

	private function detachTexture() : Void {
		if (texture == null || texture == Texture.EMPTY || texture.baseTexture == null) return;
		texture.baseTexture.off("loaded", onLoaded);
		texture.baseTexture.off("error", onTextureError);
		texture.baseTexture.off("dispose", onDispose);
		var source : Dynamic = texture.baseTexture.source;
		if (source != null && svgImageUrl != null) source.removeEventListener("error", onTextureError);
	}

	private function onTextureError() : Void {
		detachTexture();
		if (svgImageUrl != null && parent != null && !isDestroyed()) {
			// A policy may allow the original URL but not data images. Avoid Pixi's
			// URL-based SVG sizing request when falling back to native display.
			removeTextureFromCache(texture);
			svgImageUrl = null;
			loadOriginalTexture();
		} else onError();
	}

	private function onDispose() : Void {
		disposed = true;

		if (texture != null) {
			removeTextureFromCache(texture);
		}

		loaded = false;
		visibilityChanged = true;

		if (parent != null) {
			loadTexture();
		} else {
			texture = Texture.EMPTY;
		}

		this.invalidateStage();
		this.deleteNativeWidget();
	}

	private function onError() : Void {
		if (isDestroyed()) return;
		releasePictureBlob();
		if (texture != null) {
			removeTextureFromCache(texture);
		}

		loaded = false;
		failed = true;
		visibilityChanged = true;

		texture = Texture.EMPTY;

		if (parent == null && (!onlyDownload || detached)) {
			return;
		}

		errorFn("Can not load " + url);
		this.deleteNativeWidget();
	}

	private function enableSprites() : Void {
		if (untyped this.destroyed || parent == null || nativeWidget == null || (RenderSupport.printMode && Util.determineCrossOrigin(imageSource()) == "anonymous")) {
			return;
		}
		if (nativeWidget.baseTexture == null) {
			if (texture != null) {
				nativeWidget.baseTexture = texture.baseTexture;
				if (Util.getParameter("has_loaded_fix") != "0") {
					nativeWidget.baseTexture.hasLoaded = true;
				}
			} else {
				return;
			}
		}

		texture = Texture.from(nativeWidget);
		RenderSupport.on("disable_sprites", disableSprites);
	}

	private function disableSprites() : Void {
		removeTextureFromCache(texture);
		texture = Texture.EMPTY;
		RenderSupport.off("disable_sprites", disableSprites);
	}

	private function onLoaded() : Void {
		if (pendingFrame != null || detached || isDestroyed()) return;
		if (onlyDownload) releasePictureBlob();
		var current = generation;
		pendingFrame = function() {
			if (current != generation) return;
			pendingFrame = null;
			if (detached || disposed || isDestroyed()) {
				return;
			}

			try {
				var onZeroCaseFn = function() {
					if (parent != null && retries < 10) {
						retries++;
						nativeWidget.style.width = null;
						nativeWidget.style.height = null;

						Native.timer(retries * 1000, function() { if (current == generation) onLoaded(); });
					} else {
						if (forceSvg) {
							forceImageElement();
						} else {
							onError();
						}
					}
				}

				if (ORPHANED_IMAGES_FIX_ENABLED && nativeWidget != null && (nativeWidget.naturalWidth == 0. || nativeWidget.naturalHeight == 0.)) {
					onZeroCaseFn();
				} else {

				this.invalidateTransform('onLoaded');
				widgetBoundsChanged = true;
				calculateWidgetBounds();

				if (widgetBounds.maxX == 0.0) {
					onZeroCaseFn();
				} else {
					if (this.isHTMLRenderer()) {
						if (nativeWidget == null) {
							return;
						}

						if (!spriteHooksInstalled) {
							spriteHooksInstalled = true;
							this.onAdded(function() {
								RenderSupport.on("enable_sprites", enableSprites);
								return function() {
									RenderSupport.off("enable_sprites", enableSprites);
									disableSprites();
								}
							});
						}

						metricsFn(Math.isFinite(widgetBounds.maxX) ? widgetBounds.maxX : 0,
							Math.isFinite(widgetBounds.maxY) ? widgetBounds.maxY : 0);
					} else {
						metricsFn(texture.width, texture.height);
					}

					visibilityChanged = true;
					loaded = true;
					failed = false;
				}
			}} catch (e : Dynamic) {
				if (parent != null && retries < 2) {
					loadTexture();
				} else {
					onError();
				}
			};
		};
		RenderSupport.once("drawframe", pendingFrame);
	}

	private function loadTexture() : Void {
		if (isDestroyed() || parent == null) return;
		var current = ++generation;
		retries++;
		if (svgImageUrl == null && (pixiUsesSvgXhr(url) || shouldInspectSvg(url))) {
			var xhr = new js.html.XMLHttpRequest();
			pendingTexture = xhr;
			xhr.open("GET", url, true);
			if (!Platform.isIE && !Platform.isEdge) xhr.overrideMimeType("image/svg+xml");
			xhr.onload = function() {
				if (current != generation || parent == null || isDestroyed()) return;
				pendingTexture = null;
				if (xhr.status != 0 && (xhr.status < 200 || xhr.status >= 300)) {
					if (untyped Utils.getUrlFileExtension(url) == "svg") onError();
					else loadOriginalTexture();
				} else if (isSvgResponse(xhr)) {
					svgImageUrl = svgDataUrl(xhr.responseText);
					setTextureSource(svgImageUrl);
				} else {
					loadOriginalTexture();
				}
			};
			xhr.onerror = function() {
				if (current != generation || parent == null || isDestroyed()) return;
				pendingTexture = null;
				loadOriginalTexture();
			};
			FlowXhr.applyCredentials(xhr);
			xhr.send();
		} else {
			setTextureSource(imageSource());
		}
	}

	private function setTextureSource(source : String) : Void {
		setPictureTexture(Texture.fromImage(source, Util.determineCrossOrigin(source) != ''));
	}

	private function loadOriginalTexture() : Void {
		if (untyped Utils.getUrlFileExtension(url) != "svg") {
			setTextureSource(url);
			return;
		}
		// An unreadable response or a misleading SVG filename can still be an image.
		// Give Pixi an image element instead of asking it to inspect the URL again.
		var image = Browser.document.createImageElement();
		if (Util.determineCrossOrigin(url) != "") image.crossOrigin = "anonymous";
		setPictureTexture(new Texture(new BaseTexture(image)));
		image.src = url;
	}

	private function setPictureTexture(value : Texture) : Void {
		texture = value;
		pushTextureToCache(texture);

		if (texture.baseTexture == null || texture.baseTexture == untyped __js__("undefined")) {
			onError();
		} else {
			// Some HTML hosts leave Pixi's image loading to the browser, without
			// forwarding the element's error to the base texture.
			var base = texture.baseTexture;
			if (svgImageUrl != null && !base.hasLoaded && !base.isLoading) {
				if (untyped base.source.complete && base.source.naturalWidth == 0) {
					onTextureError();
					return;
				}
				untyped base.source.addEventListener("error", onTextureError);
			}
			if (texture.baseTexture.hasLoaded) {
				onLoaded();
			}

			texture.baseTexture.on("loaded", onLoaded);
			texture.baseTexture.on("error", onTextureError);
			texture.baseTexture.on("dispose", onDispose);
		}
	}

	public override function getLocalBounds(?rect : Rectangle) : Rectangle {
		rect = localBounds.getRectangle(rect);

		if (this.filterPadding != 0.0) {
			rect.x -= this.filterPadding;
			rect.y -= this.filterPadding;
			rect.width += this.filterPadding * 2.0;
			rect.height += this.filterPadding * 2.0;
		}

		return rect;
	}

	public override function getBounds(?skipUpdate : Bool, ?rect : Rectangle) : Rectangle {
		if (!skipUpdate) {
			updateTransform();
		}

		if (untyped this._boundsID != untyped this._lastBoundsID)
		{
			calculateBounds();
		}

		return _bounds.getRectangle(rect);
	}

	public function calculateBounds() : Void {
		_bounds.minX = localBounds.minX * worldTransform.a + localBounds.minY * worldTransform.c + worldTransform.tx;
		_bounds.minY = localBounds.minX * worldTransform.b + localBounds.minY * worldTransform.d + worldTransform.ty;
		_bounds.maxX = localBounds.maxX * worldTransform.a + localBounds.maxY * worldTransform.c + worldTransform.tx;
		_bounds.maxY = localBounds.maxX * worldTransform.b + localBounds.maxY * worldTransform.d + worldTransform.ty;
	}

	private inline function isDestroyed() : Bool {
		return untyped this._destroyed || untyped this.destroyed;
	}

	private inline function isCurrentWidget(widget : Dynamic) : Bool {
		return widget != null && widget == nativeWidget && !detached && !disposed && !isDestroyed();
	}

	private function inspectionKey() : String {
		if (url.length > 1024 || useCrossOrigin) return null;
		var source = try new URL(url, Browser.document.baseURI) catch (e : Dynamic) return null;
		if ((source.protocol != "https:" && source.protocol != "http:") || source.origin != Browser.location.origin ||
			source.username != "" || source.password != "" || source.href.length > 1024) return null;
		// A service worker may supply a different representation on every fetch.
		// Sandboxed documents can also deny access to the controller altogether.
		try {
			var workers = Browser.navigator.serviceWorker;
			if (workers != null && workers.controller != null) return null;
		} catch (e : Dynamic) return null;
		if (svgCredentialVersion != FlowXhr.credentialVersion) resetSvgInspections();
		source.hash = "";
		return source.href;
	}

	private static function resetSvgInspections() : Void {
		stopObservingInspections();
		plainSvgs = new js.lib.Map();
		inspecting = new js.lib.Map();
		svgKeyUnits = 0;
		svgCredentialVersion = FlowXhr.credentialVersion;
	}

	// The page's Resource Timing buffer may already be full. Share one observer
	// across active reads, without resizing or clearing the page's timeline.
	private static function observeInspections() : Void {
		if (js.Syntax.code("typeof PerformanceObserver !== 'function'")) return;
		try {
			inspectionObserver = new js.html.PerformanceObserver(function(list, observer) {
				if (observer == inspectionObserver) collectInspections(list.getEntries());
			});
			if (untyped inspectionObserver.takeRecords == null) stopObservingInspections();
			else inspectionObserver.observe({entryTypes: ["resource"]});
		} catch (e : Dynamic) {
			// Older hosts can still supply an entry through getEntriesByName.
			stopObservingInspections();
		}
	}

	private static function stopObservingInspections() : Void {
		if (inspectionObserver != null) {
			inspectionObserver.disconnect();
			inspectionObserver = null;
		}
	}

	private static function collectInspections(entries : Array<js.html.PerformanceEntry>) : Void {
		for (entry in entries) {
			if (entry.entryType != "resource") continue;
			var hash = entry.name.indexOf("#flow-svg-");
			if (hash < 0) continue;
			var read = inspecting.get(entry.name.substring(0, hash));
			if (read == null || entry.name != read.timingUrl) continue;
			// Observer and timeline can expose the same object. Two distinct
			// entries for a tag are ambiguous, even if their sizes agree.
			if (read.entry != null && read.entry != entry) read.timingUrl = null;
			else read.entry = entry;
		}
	}

	// Chrome includes the fragment in Resource Timing, but not in the HTTP
	// request. Tag only the inspection XHR; the image keeps its original view.
	private static function beginInspection(key : String) : SvgInspection {
		if (key == null) return null;
		var active = inspecting.get(key);
		if (active != null) {
			// Neither completion should publish a decision for overlapping reads.
			active.pending++;
			active.timingUrl = null;
			return active;
		}
		if (inspecting.size >= MAX_SVG_INSPECTIONS) return null;
		try {
			var nonce = Browser.window.crypto.getRandomValues(new Uint8Array(16));
			var tag = key + "#flow-svg-" + untyped nonce.join("-");
			active = { timingUrl: tag, start: Browser.window.performance.now(), pending: 1, entry: null };
			if (inspecting.size == 0) observeInspections();
			inspecting.set(key, active);
			return active;
		} catch (e : Dynamic) return null;
	}

	private static inline function freshSvg(proof : SvgFreshness, now : Float) : Bool {
		return proof != null && proof.wall > now && Browser.window.performance != null &&
			(untyped Browser.window.performance.now != null) && proof.monotonic > Browser.window.performance.now();
	}

	private static function rememberPlainSvg(xhr : js.html.XMLHttpRequest, key : String, started : Float, read : SvgInspection, previous : SvgFreshness) : Void {
		if (xhr.status != 200 || xhr.responseURL != key || xhr.getResponseHeader("Vary") != null || xhr.getResponseHeader("Pragma") != null) return;
		// max-age by itself does not prevent a reload replacing the representation.
		var policy = xhr.getResponseHeader("Cache-Control");
		if (policy == null) return;
		var directives = ~/\s*,\s*/g.split(policy.toLowerCase());
		var maxAge = ~/^max-age=(\d+)$/;
		if (directives.length != 3 || !directives.remove("public") || !directives.remove("immutable") || !maxAge.match(directives[0])) return;
		if (xhr.getResponseHeader("Age") != null || read.timingUrl == null) return;
		// XHR load can precede delivery of the observer callback. Route all
		// queued entries, including those for other simultaneous inspections.
		if (inspectionObserver != null) {
			try collectInspections(inspectionObserver.takeRecords()) catch (e : Dynamic) {
				stopObservingInspections();
				return;
			}
		}
		if (read.timingUrl == null) return;
		collectInspections(Browser.window.performance.getEntriesByName(read.timingUrl, "resource"));
		if (read.timingUrl == null || read.entry == null) return;
		var entry : Dynamic = read.entry;
		if (entry.initiatorType != "xmlhttprequest" || !(entry.startTime >= read.start) || entry.responseStatus != 200 ||
			entry.workerStart != 0 || entry.redirectEnd != 0 || !(entry.encodedBodySize > 0)) return;

		var date = js.lib.Date.parse(xhr.getResponseHeader("Date"));
		var lifetime = Std.parseFloat(maxAge.matched(1)) * 1000;
		var proof : SvgFreshness;
		// Only a full network body can start a lifetime. Resource Timing counts
		// 300 bytes for headers alone (e.g. a 304); those are not a fresh body.
		if (entry.deliveryType == "" && entry.transferSize == 300 + entry.encodedBodySize) {
			var duration = Math.min(60000, Math.min(0, date - started) + lifetime);
			proof = { wall: started + duration, monotonic: read.start + duration,
				date: date, lifetime: lifetime, size: entry.encodedBodySize };
		} else if (entry.deliveryType == "cache" && entry.transferSize == 0 && previous != null &&
			previous.date == date && previous.lifetime == lifetime && previous.size == entry.encodedBodySize) {
			// Losing the decoded image doesn't end an existing immutable guarantee.
			// Keep only the original network deadlines, never renew them on a cache hit.
			proof = previous;
		} else return;
		var now = js.lib.Date.now();
		if (freshSvg(proof, now)) {
			if (!plainSvgs.has(key)) {
				while (plainSvgs.size >= MAX_SVG_INSPECTIONS || svgKeyUnits + key.length > MAX_SVG_KEY_UNITS) {
					svgKeyUnits -= evict(plainSvgs, function(expiry) return expiry.wall <= now);
				}
				svgKeyUnits += key.length;
			}
			plainSvgs.set(key, proof);
		}
	}

	private function forceImageElement(?tagName : String = "img") : Void {
		if (!isCurrentWidget(nativeWidget)) return;

		forceSvg = false;
		// Keep attributes, styles and access listeners installed during the XHR.
		if (nativeWidget.tagName.toLowerCase() == tagName) {
			loadImageSource();
		} else {
			createNativeWidget(tagName);
		}
	}

	private function createNativeWidget(?tagName : String = "img") : Void {
		if (!isNativeWidget) {
			return;
		}

		if (cancelInspection != null) cancelInspection();
		releasePictureBlob();
		// Recreating a widget can resolve the same URL to a new representation.
		svgImageUrl = null;
		forceSvg = Platform.isChrome && shouldInspectSvg(url);
		this.deleteNativeWidget();

		nativeWidget = Browser.document.createElement(tagName);
		this.updateClipID();
		nativeWidget.className = 'nativeWidget';
		if (this.className != null && this.className != '') {
			nativeWidget.classList.add(this.className);
		}
		nativeWidget.style.visibility = 'hidden';
		nativeWidget.alt = altText;
		isNativeWidget = true;

		if (headers.length != 0) {
			loadQueuedPicture();
		} else if (forceSvg) {
			var widget = nativeWidget;
			var key = inspectionKey();
			var inspections = plainSvgs;
			var started = js.lib.Date.now();
			var expiry = key == null ? null : inspections.get(key);
			if (expiry != null) {
				if (freshSvg(expiry, started)) {
					// Require a synchronous native image cache hit too. On eviction cancel
					// the pending image update and inspect the new response as usual.
					widget.src = url;
					if (widget.complete && widget.naturalWidth > 0) {
						forceSvg = false;
						widget.onload = onLoaded;
						widget.onerror = onError;
						return;
					}
					widget.removeAttribute("src");
				} else expiry = null;
				if (inspections.delete(key)) svgKeyUnits -= key.length;
			}
			var svgXhr = new js.html.XMLHttpRequest();
			if (!Platform.isIE && !Platform.isEdge)
				svgXhr.overrideMimeType('image/svg+xml');
			var read = beginInspection(key);
			function finish() {
				if (read == null) return;
				if (--read.pending == 0 && inspecting.get(key) == read) {
					inspecting.delete(key);
					if (inspecting.size == 0) stopObservingInspections();
				}
				read = null;
				cancelInspection = null;
			}
			if (read != null) {
				svgXhr.onloadend = finish;
				cancelInspection = function() {
					svgXhr.onload = svgXhr.onerror = null;
					finish();
					if (untyped svgXhr.abort != null) svgXhr.abort();
				};
			}

			svgXhr.onload = function () {
				// Preloads intentionally have no parent. Only ignore a stale widget or a disposed clip.
				if (!isCurrentWidget(widget)) {
					finish();
					return;
				}

				try {
					if (isSvgResponse(svgXhr)) {
						prepareSvg(svgXhr.responseText, imageMime(svgXhr));
						if (svgImageUrl == null && read != null && inspections == plainSvgs) rememberPlainSvg(svgXhr, key, started, read, expiry);
					}
				} catch (e : Dynamic) {
					// Fall back to the original image source.
				}
				finish();
				forceImageElement();
			};
			svgXhr.onerror = function() {
				finish();
				if (isCurrentWidget(widget)) forceImageElement();
			};

			try {
				svgXhr.open('GET', read != null && read.timingUrl != null ? read.timingUrl : url, true);
				FlowXhr.applyCredentials(svgXhr);
				svgXhr.send();
			} catch (e : Dynamic) {
				finish();
				throw e;
			}
		} else {
			loadImageSource();
		}
	}

	private function imageSource() : String {
		return svgImageUrl != null ? svgImageUrl : pictureBlob != null ? pictureBlob : url;
	}

	private function prepareSvg(svg : String, mime : String) : Void {
		if (svg.indexOf("data:img/") >= 0) {
			svgImageUrl = svgDataUrl(svg);
		} else if (svg.indexOf("foreignObject") >= 0) {
			var warning = 'Warning! SVG (' + url + ') has a <foreignObject> inside, which could effect file size and ability to take a screenshot';
			untyped console.warn(warning);
			errorFn(warning);
			svgImageUrl = svgDataUrl(svg);
		} else if (mime != "image/svg+xml") {
			// A generic XML document cannot reliably be decoded by an image element.
			svgImageUrl = svgDataUrl(svg);
		}
	}

	private function loadQueuedPicture() : Void {
		var widget = nativeWidget;
		var current = ++generation;
		var keep = false;
		var fields = headers.filter(function(header) {
			if (header.length < 2) return false;
			if (header[0] != 'keepInRequestCache') return true;
			if (header[1] == 'true') keep = true;
			return false;
		});
		function deliver(blob : js.html.Blob) : Void {
			if (current != generation || widget != nativeWidget || disposed || isDestroyed()) return;
			// A settled promise can run between removal and an already queued add.
			// Let that add deliver the result, or retirement drop it with this generation.
			if (detached) {
				pendingDelivery = function() deliver(blob);
				return;
			}
			if (blob == null) {
				onError();
				return;
			}
			var hash = url.indexOf('#');
			pictureBlob = URL.createObjectURL(blob) + (hash < 0 ? '' : url.substr(hash));
			var mime = StringTools.trim(blob.type.split(';')[0]).toLowerCase();
			if (!forceSvg || (StringTools.startsWith(mime, 'image/') && mime != 'image/svg+xml')) {
				forceImageElement();
				return;
			}
			// Inspect exactly the bytes selected by the header-bearing request. Keep
			// the original blob available if a replacement data image is disallowed.
			var reader = new js.html.FileReader();
			reader.onloadend = function() {
				if (current != generation || !isCurrentWidget(widget)) return;
				var text : String = reader.result;
				if (text != null && (mime == 'image/svg+xml' || hasSvgRoot(text))) prepareSvg(text, mime);
				forceImageElement();
			};
			reader.readAsText(blob);
		}
		requestQueue.requestPicture(url, fields, keep).then(deliver).catchError(function(_) deliver(null));
	}

	private function releasePictureBlob() : Void {
		if (pictureBlob != null) {
			URL.revokeObjectURL(pictureBlob.split('#')[0]);
			pictureBlob = null;
		}
	}

	public override function destroy(?options : EitherType<Bool, DestroyOptions>) : Void {
		if (cancelInspection != null) cancelInspection();
		if (usesTexture || headers.length != 0) {
			off("removed", onPictureRemoved);
			retirePicture();
		}
		super.destroy(options);
	}

	private function loadImageSource() : Void {
		// A bare URL cannot reproduce a header-selected response.
		if (headers.length != 0 && pictureBlob == null) return;
		if (useCrossOrigin) nativeWidget.crossOrigin = Util.determineCrossOrigin(imageSource());
		nativeWidget.onload = onLoaded;
		nativeWidget.onerror = svgImageUrl == null ? onError : fallbackImageSource;
		nativeWidget.src = imageSource();
	}

	private function fallbackImageSource() : Void {
		if (!isCurrentWidget(nativeWidget)) return;
		svgImageUrl = null;
		loadImageSource();
	}

	public function switchUseCrossOrigin(useCrossOrigin) : Void {
		if (this.useCrossOrigin != useCrossOrigin) {
			this.useCrossOrigin = useCrossOrigin;

			if (useCrossOrigin) nativeWidget.crossOrigin = Util.determineCrossOrigin(imageSource())
			else nativeWidget.crossOrigin = null;
		}
	}

	public function setPictureReferrerPolicy(referrerpolicy) : Void {
		if (nativeWidget != null) {
			nativeWidget.referrerPolicy = referrerpolicy;
		}
	}

	public function calculateWidgetBounds() : Void {
		if (!widgetBoundsChanged) {
			return;
		}

		if (this.isHTMLRenderer()) {
			if (nativeWidget == null) {
				widgetBounds.clear();
			} else {
				nativeWidget.style.width = null;
				nativeWidget.style.height = null;

				widgetBounds.minX = 0;
				widgetBounds.minY = 0;

				if (nativeWidget.naturalWidth != null && nativeWidget.naturalHeight != null && (nativeWidget.naturalWidth > 0 || nativeWidget.naturalHeight > 0)) {
					widgetBounds.maxX = nativeWidget.naturalWidth;
					widgetBounds.maxY = nativeWidget.naturalHeight;
				} else if (isSvg) {
					var svgElement = nativeWidget.children[0];
					if (svgElement != null) {
						var viewBox = svgElement.viewBox.baseVal;
						var IMG_STANDARD_WIDTH = 300;
						var IMG_STANDARD_HEIGHT = 150;
						var svgWidth = viewBox.width;
						var svgHeight = viewBox.height;
						var scale = Math.min(1, Math.min(IMG_STANDARD_WIDTH / svgWidth, IMG_STANDARD_HEIGHT / svgHeight));
						widgetBounds.maxX = svgWidth * scale;
						widgetBounds.maxY = svgHeight * scale;
					}
				} else {
					Browser.document.body.appendChild(nativeWidget);

					widgetBounds.maxX = nativeWidget.clientWidth * RenderSupport.backingStoreRatio;
					widgetBounds.maxY = nativeWidget.clientHeight * RenderSupport.backingStoreRatio;

					this.addNativeWidget();
				}
			}
		} else {
			widgetBounds.minX = 0;
			widgetBounds.minY = 0;
			widgetBounds.maxX = texture.width;
			widgetBounds.maxY = texture.height;
		}

		widgetBoundsChanged = false;
	}

	public static function clearPictureRequestCache() {
		svgHints.clear();
		resetSvgInspections();
		requestQueue.clearCache();
	}
}
