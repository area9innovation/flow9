import js.html.WheelEvent;
import haxe.Json;
import haxe.extern.EitherType;
import js.Browser;
import pixi.core.display.DisplayObject;
import pixi.core.math.Point;

using DisplayObjectHelper;

class WebClip extends NativeWidgetClip {
	private var iframe : Dynamic = null;
	private var htmlPageWidth : Dynamic = null;
	private var htmlPageHeight : Dynamic = null;
	private var shrinkToFit : Dynamic = null;
	private var noScroll : Bool = false;
	private var passEvents : Bool = false;
	private var acceptsFrameEvents : Bool = true;
	private var onCrossDomainMessage : js.html.MessageEvent -> Void;

	private static function isUrl(str) : Bool {
		return ~/^(\S+[.?][^\/\s]+(\/\S+|\/|))$/g.match(str);
	}

	private function appendReloadBlock() : Void {
		var div = Browser.document.createElement("div");
		div.style.cssText= "z-index: 101; position: absolute; top: 0; left: 0; width: 100%; height: 20px; opacity: 0.6;";

		var img = Browser.document.createElement("img");
		img.style.cssText = "position: absolute; height: 20px; width: 20px; top: 0; right: 0; background: #BEBEBE;";
		untyped img.src = "images/realhtml_reload.png";
		div.appendChild(img);

		var span = Browser.document.createElement("span");
		span.style.cssText = "position: absolute; right: 25px; top: 0px; color: white; display: none;";
		span.innerHTML = "Reload the page";
		div.appendChild(span);

		img.onmouseover = function(e : Dynamic) {
			div.style.background = "linear-gradient(to bottom right, #36372F, #ACA9A4)";
			span.style.display = "block";
			img.style.background = "none";
		}

		untyped img.onmouseleave = function(e : Dynamic) {
			div.style.background = "none";
			span.style.display = "none";
			img.style.background = "#BEBEBE";
		}

		div.onclick = function(e : Dynamic) {
			iframe.src = iframe.src;
		}

		nativeWidget.appendChild(div);
	}

	public function new(url : String, domain : String, useCache : Bool, reloadBlock : Bool, cb : Array<String> -> String, ondone : String -> Void, shrinkToFit : Bool, ?sandbox : String) {
		super();

		if (domain != "") {
			try { Browser.document.domain = domain; } catch(e : Dynamic) { Errors.report("Can not set RealHTML domain" + e); }
		}

		this.keepNativeWidget = true;
		this.initNativeWidget();

		if (Platform.isIOS) {
			// To restrict size of iframe
			untyped nativeWidget.style.webkitOverflowScrolling = 'touch';
			nativeWidget.style.overflowY = "scroll";
		}

		this.shrinkToFit = shrinkToFit;

		iframe = Browser.document.createElement("iframe");
		if (sandbox != null) {
			iframe.setAttribute("sandbox", sandbox);
		}
		iframe.style.visibility = "hidden";

		if (this.isHTMLRenderer()) {
			iframe.className = 'nativeWidget';
			iframe.style.pointerEvents = 'auto';
		}

		if (isUrl(url) || Platform.isIE || Platform.isEdge) {
			iframe.src = url;
		} else {
			iframe.srcdoc = url;
		}

		iframe.allowFullscreen = true;
		iframe.frameBorder = "no";
		iframe.callflow = function(args : Array<String>) { return acceptsFrameEvents ? cb(args) : ""; };

		iframe.id = nativeWidget.id + "_iframe";
		nativeWidget.appendChild(iframe);

		if (reloadBlock) {
			appendReloadBlock();
		}

		// A saved host call can outlive the iframe. Keep the current window and any
		// pending work together under a weak key so neither pins a detached page.
		var currentLoad : js.lib.WeakMap<Void -> Void> = null;
		on("removed", function() {
			acceptsFrameEvents = false;
			removeCrossDomainListener();
		});
		on("added", function() {
			acceptsFrameEvents = true;
			// Reparenting before the next draw can retain the document. A new browsing context gets its own load.
			var win = iframe.contentWindow;
			if (currentLoad != null && currentLoad.has(win)) {
				var resume = currentLoad.get(win);
				if (resume != null) {
					currentLoad.set(win, null);
					resume();
				} else if (onCrossDomainMessage != null) Browser.window.addEventListener('message', onCrossDomainMessage);
			}
		});
		iframe.onload = function() {
			removeCrossDomainListener();
			onCrossDomainMessage = null;
			var load = new js.lib.WeakMap<Void -> Void>();
			currentLoad = load;
			var win = iframe.contentWindow;
			if (win == null) return;
			load.set(win, acceptsFrameEvents ? null : iframe.onload);
			if (!acceptsFrameEvents) return;
			try {
				var iframeDocument = iframe.contentWindow.document;
				try {
					if (!this.isHTMLRenderer()) {
						iframeDocument.addEventListener('mousemove', onContentMouseMove, false);
						if (Native.isTouchScreen()) {
							iframeDocument.addEventListener('touchstart', onContentMouseMove, false);
						}
					} else if (this.passEvents) {
						var listenAndDispatch = function(eventName : String) {
							iframeDocument.addEventListener(eventName, function(e : Dynamic) {
								var pos0 = Util.getPointerEventPosition(e);
								var iframeBoundingRect = iframe.getBoundingClientRect();
								var pos = new Point(
									pos0.x * this.worldTransform.a + iframeBoundingRect.x,
									pos0.y * this.worldTransform.d + iframeBoundingRect.y
								);
								var emittedEventName = (Platform.isSafari && Platform.isMobile) ? switch (eventName) {
									case "pointerdown": "mousedown";
									case "pointerup": "mouseup";
									case "pointermove": "mousemove";
									default: eventName;
								} : eventName;

								RenderSupport.emitMouseEvent(RenderSupport.PixiStage, emittedEventName, pos.x, pos.y);
							}, false);
						}

						if (Platform.isSafari && !Platform.isMobile) {
							listenAndDispatch('mousedown');
							listenAndDispatch('mouseup');
							listenAndDispatch('mousemove');
						} else {
							listenAndDispatch('pointerdown');
							listenAndDispatch('pointerup');
							listenAndDispatch('pointermove');
						}
					}

					if (this.noScroll) {
						untyped iframeDocument.body.style["overflow"] = "hidden";
					}

					if (this.noScroll || this.passEvents) {
						iframeDocument.addEventListener('wheel', function (e) {
							RenderSupport.provideEvent(e);
						}, true);
					}

					if (shrinkToFit) {
						try {
							this.htmlPageWidth = iframeDocument.body.scrollWidth;
							this.htmlPageHeight = iframeDocument.body.scrollHeight;
							applyShrinkToFit();
						} catch(e : Dynamic) {
							// if we can't get the size of the html page, we can't do shrink so disable it
							this.shrinkToFit = false;
							Errors.report(e);
							applyNativeWidgetSize();
						}
					}

					ondone("OK");
					if (acceptsFrameEvents) {
						connectPage(url);
					} else if (iframe.onload != null) {
						// Temporary removal inside ondone: resume only the bridge, not the load notification or input setup.
						load.set(win, function() {
							try { connectPage(url); } catch (e : Dynamic) { Errors.report(e); }
						});
					}
				} catch(e : Dynamic) { Errors.report(e); if (acceptsFrameEvents) ondone(e); }
			} catch(e : Dynamic) {
				if (!acceptsFrameEvents) return;
				// Keep working in case of CORS error
				onCrossDomainMessage = function(e : js.html.MessageEvent) {
					try {
						if (e.source != null && iframe.contentWindow == e.source) {
							var message = Json.parse(e.data);
							if (message == null || !Std.isOfType(message.args, Array)) return;
							if (message.operation == "callflow") {
								cb(message.args);
							} else if (message.operation == "wheel" && (noScroll || passEvents) && message.args.length > 0) {
								RenderSupport.provideEvent(new WheelEvent("wheel", Json.parse(message.args[0])));
							} else if (passEvents && (message.operation == "pointermove" || message.operation == "pointerdown" || message.operation == "pointerup") && message.args.length > 0) {
								var pos0 = Util.getPointerEventPosition(Json.parse(message.args[0]));
								var iframeBoundingRect = iframe.getBoundingClientRect();
								var pos = new Point(
									pos0.x * this.worldTransform.a + iframeBoundingRect.x,
									pos0.y * this.worldTransform.d + iframeBoundingRect.y
								);
								var emittedEventName = (Platform.isSafari && Platform.isMobile) ? switch (message.operation) {
									case "pointerdown": "mousedown";
									case "pointerup": "mouseup";
									case "pointermove": "mousemove";
									default: message.operation;
								} : message.operation;

								RenderSupport.emitMouseEvent(RenderSupport.PixiStage, emittedEventName, pos.x, pos.y);
							}
						}
					} catch(e : Dynamic) { Errors.report(e); }
				}
				Browser.window.addEventListener('message', onCrossDomainMessage);
				ondone("OK");
			}
		};
	}

	private function connectPage(url : String) : Void {
		if (Platform.isIOS && (url.indexOf("flowjs") >= 0 || url.indexOf("lslti_provider") >= 0)) {
			iframe.scrolling = "no";
		}
		iframe.contentWindow.callflow = iframe.callflow;
		iframe.contentWindow.is_callflow_defined = true;
		if (iframe.contentWindow.pushCallflowBuffer) {
			iframe.contentWindow.pushCallflowBuffer();
		}
		if (Platform.isIOS && iframe.contentWindow.setSplashScreen != null) {
			iframe.scrolling = "no";
		}
	}

	private function removeCrossDomainListener() : Void {
		if (onCrossDomainMessage != null) Browser.window.removeEventListener('message', onCrossDomainMessage);
	}

	public override function destroy(?options : EitherType<Bool, DestroyOptions>) : Void {
		acceptsFrameEvents = false;
		iframe.onload = null;
		removeCrossDomainListener();
		onCrossDomainMessage = null;
		super.destroy(options);
	}

	private function applyShrinkToFit() {
		if (this.getClipVisible() && nativeWidget != null && iframe != null && shrinkToFit && htmlPageHeight != null && htmlPageWidth != null) {
			var scaleH = nativeWidget.clientHeight / this.htmlPageHeight;
			var scaleW = nativeWidget.clientWidth / this.htmlPageWidth;
			var scaleWH = Math.min(1.0, Math.min(scaleH, scaleW));

			iframe.border = "0";
			iframe.style.position = "relative";
			untyped iframe.style["-ms-zoom"] = scaleWH;
			untyped iframe.style["-moz-transform"] = "scale(" + scaleWH + ")";
			untyped iframe.style["-moz-transform-origin"] = "0 0";
			untyped iframe.style["-o-transform"] = "scale(" + scaleWH + ")";
			untyped iframe.style["-o-transform-origin"] = "0 0";
			untyped iframe.style["-webkit-transform"] = "scale(" + scaleWH + ")";
			untyped iframe.style["-webkit-transform-origin"] = "0 0";
			untyped iframe.style["transform"] = "scale(" + scaleWH + ")";
			untyped iframe.style["transform-origin"] = "0 0";

			iframe.width = iframe.clientWidth = htmlPageWidth;
			iframe.height = iframe.clientHeight = htmlPageHeight;
			iframe.style.width = htmlPageWidth;
			iframe.style.height = htmlPageHeight;
			iframe.style.visibility = "visible";
		}
	}

	private function applyNativeWidgetSize() {
		if (this.getClipVisible() && nativeWidget != null && iframe != null) {
			// Explicitly set w/h (for iOS at least it does not work with "100%")
			iframe.style.width = nativeWidget.style.width;
			iframe.style.height = nativeWidget.style.height;
			iframe.style.visibility = "visible";
		}
	}

	private function onContentMouseMove(e : Dynamic) {
		var iframeZorder : Int = Math.floor(Std.parseInt(nativeWidget.style.zIndex) / 1000);
		var localStages = RenderSupport.PixiStage.children;
		var i = localStages.length - 1;

		while (i > iframeZorder) {
			var pos = Util.getPointerEventPosition(e);

			RenderSupport.setMousePosition(pos);

			if (RenderSupport.getClipAt(localStages[i], RenderSupport.MousePos, true, 0.0) != null) {
				untyped localStages[i].view.style.pointerEvents = "all";
				untyped localStages[iframeZorder].view.style.pointerEvents = "none";

				untyped RenderSupport.PixiRenderer.view = untyped localStages[i].view;

				if (e.type == "touchstart") {
					RenderSupport.emitMouseEvent(RenderSupport.PixiStage, "mousedown", pos.x, pos.y);
					RenderSupport.emitMouseEvent(RenderSupport.PixiStage, "mouseup", pos.x, pos.y);
				}

				return;
			}

			i--;
		}
	}

	public override function updateNativeWidgetStyle() {
		super.updateNativeWidgetStyle();

		if (nativeWidget.getAttribute("tabindex") != null) {
			iframe.setAttribute("tabindex", nativeWidget.getAttribute("tabindex")); // Needed to the correct tab order of iframe elements
			nativeWidget.removeAttribute("tabindex"); // FF set focus to div if it has tabindex
		}

		if (this.getClipVisible()) {
			if (this.shrinkToFit) {
				applyShrinkToFit();
			} else {
				applyNativeWidgetSize();
			}
		}
	}

	public function getDescription() : String {
		return 'WebClip (url = ${iframe.src})';
	}

	public function hostCall(name : String, args : Array<String>) : String {
		try {
			return untyped iframe.contentWindow[name].apply(iframe.contentWindow, args);
		} catch (e : Dynamic) {
			Errors.report("Error in hostCall: " + name + ", arg: " + Std.string(args));
			Errors.report(e);
		}
		return "";
	}

	public function setDisabled(disable : Bool) : Void {
		iframe.style.pointerEvents = disable ? 'none' : 'auto';
	}

	public function setNoScroll() : Void {
		this.noScroll = true;
	}

	public function setPassEvents() : Void {
		this.passEvents = true;
	}

	public function setSandBox(value : String) : Void {
		var alreadyApplied = iframe.getAttribute("sandbox") == value;
		iframe.sandbox = value;
		// WebKit/Safari only evaluates the sandbox attribute at navigation time. Since the
		// iframe src is assigned in the constructor (before this style is processed), the
		// attribute would otherwise never take effect on Safari, letting embedded players
		// (e.g. Vimeo) call window.top.location. Re-trigger navigation so the sandbox applies.
		if (!alreadyApplied && Platform.isSafari && untyped iframe.src != null && iframe.src != "") {
			// Save and clear the onload handler to prevent ondone() being called twice
			var savedOnLoad = iframe.onload;
			iframe.onload = null;
			untyped iframe.src = iframe.src;  // Re-trigger navigation with sandbox now set
			iframe.onload = savedOnLoad;       // Restore for any subsequent reloads
		}
	}

	public function evalJS(code : String) : Void {
		if (iframe.contentWindow != null) {
			iframe.contentWindow.postMessage(code, '*');
		}
	}
}
