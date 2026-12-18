import js.Browser;
import js.lib.Promise;
import js.lib.Set;
import haxe.extern.EitherType;
import pixi.core.display.DisplayObject.DestroyOptions;

class MathJaxClip extends NativeWidgetClip {

	private static var mathJaxReady : Promise<Bool>;
	private static var loaded = false;
	// A failed resource can still have a host-owned fallback pending. Only a
	// terminal load attempt hands a retry of that source to a new Flow request.
	private static var hostFailure : {script : js.html.ScriptElement, terminal : Bool};
	private static var hostScriptAtStartup : js.html.Element;
	private static inline var hostWaitMs = 30000;
	private static var pending : Set<MathJaxClip>;
	private var pendingLaTeX : Null<String>;

	public static function __init__() {
		if (untyped __js__("typeof document !== 'undefined'")) {
			hostScriptAtStartup = Browser.document.getElementById('MathJax-script');
			// Resource errors do not bubble. Remember errors even before the first clip.
			Browser.document.addEventListener('error', rememberHostFailure, true);
		}
	}

	private static function rememberHostFailure(event : js.html.Event) : Void {
		var script : js.html.ScriptElement = cast event.target;
		if (script.tagName == 'SCRIPT' && script.id == 'MathJax-script') hostFailure = {script: script, terminal: false};
	}

	public function new(laTeX : String) {
		super();
		if (nativeWidget == null) {
			isNativeWidget = true;
			createNativeWidget();
		}
		// Even when warm, let a synchronous initial subscription supply the latest text.
		queueRender(laTeX);
	}

	private function queueRender(laTeX : String) : Void {
		pendingLaTeX = laTeX;
		if (pending == null) {
			// A host load may never settle. Only the shared queue waits on its promise.
			pending = new Set();
			loadMathJax().then(flushPending);
		}
		pending.add(this);
		once('removed', suspendRender);
	}

	private static function flushPending(ready : Bool) : Void {
		var batch = pending;
		pending = null;
		batch.forEach(function(clip, _, _) {
			clip.off('removed', clip.suspendRender);
			var latest = clip.pendingLaTeX;
			clip.pendingLaTeX = null;
			if (ready && latest != null) {
				// A synchronous engine error must not strand the rest of the batch.
				try updateMathJaxClip(clip, latest) catch (error : Dynamic) {
					trace('MathJax rendering failed: ' + error);
				}
			}
		});
	}

	// Native forms can detach a clip without destroying it. Keep its text on the
	// clip alone, so a later reparent can resume without rooting discarded forms.
	private function suspendRender() : Void {
		if (pending != null && pending.delete(this)) once('added', resumeRender);
	}

	private function resumeRender() : Void {
		if (pendingLaTeX != null) queueRender(pendingLaTeX);
	}

	public override function destroy(?options : EitherType<Bool, DestroyOptions>) : Void {
		if (pending != null) pending.delete(this);
		pendingLaTeX = null;
		super.destroy(options);
	}

	private static function waitForHostScript(original : js.html.ScriptElement) : Promise<Dynamic> {
		return new Promise(function(resolve, reject) {
			var document = Browser.document;
			var completionTimer = 0;
			var stopRecovery = function() {};
			var stopWatching = function() {};
			function finish(script : js.html.ScriptElement, terminal : Bool) {
				var selected = document.getElementById('MathJax-script');
				// A host error handler may already have replaced the failed tag.
				// Its replacement owns the next load/error event and all pending clips.
				if (selected != null && selected.tagName == 'SCRIPT' && selected != script) return;
				var engine : Dynamic = untyped window.MathJax;
				if (engine != null && engine.startup != null && engine.startup.promise != null) {
					stopWatching();
					hostFailure = null;
					resolve(null);
				} else if (!terminal) {
					// The host still owns the failed tag during its fallback window.
					// All viewers continue sharing this attempt until it settles.
					hostFailure = {script: script, terminal: false};
					completionTimer = Browser.window.setTimeout(function() { finish(script, true); }, hostWaitMs);
				} else {
					hostFailure = {script: script, terminal: true};
					stopWatching();
					reject('Host MathJax script did not initialize');
				}
			}
			function scriptEvent(event : js.html.Event) {
				var script : js.html.ScriptElement = cast event.target;
				if (script.tagName != 'SCRIPT' || script.id != 'MathJax-script' || script != document.getElementById(script.id)) return;
				stopRecovery();
				Browser.window.clearTimeout(completionTimer);
				// Capture sees the event before the host's onload/onerror handlers.
				// Decide which tag completed only after those handlers have run.
				completionTimer = Browser.window.setTimeout(function() { finish(script, false); }, 0);
			}
			document.addEventListener('load', scriptEvent, true);
			document.addEventListener('error', scriptEvent, true);
			stopWatching = function() {
				stopRecovery();
				Browser.window.clearTimeout(completionTimer);
				document.removeEventListener('load', scriptEvent, true);
				document.removeEventListener('error', scriptEvent, true);
			};
			if (hostFailure != null && hostFailure.script == original) {
				if (hostFailure.terminal) {
					// This new attempt may retry the host's selected source only after
					// the previous attempt ended. Pending clip edits never touch a tag.
					hostFailure = null;
					var replacement = document.createScriptElement();
					for (attribute in original.attributes) replacement.setAttribute(attribute.name, attribute.value);
					if (untyped original.nonce) untyped replacement.nonce = original.nonce;
					original.parentNode.replaceChild(replacement, original);
				} else {
					finish(original, false);
				}
			} else if (original == hostScriptAtStartup) {
				// If the document is still loading, its load event waits for these
				// existing scripts. Afterwards there is no such completion signal.
				if (Browser.document.readyState != 'complete') {
					var documentLoaded = function(_) { finish(original, false); };
					Browser.window.addEventListener('load', documentLoaded);
					stopRecovery = function() { Browser.window.removeEventListener('load', documentLoaded); };
				} else {
					// Elapsed time cannot tell a failed script from a slow one. A late
					// load (or the host's own replacement) must still wake all live clips.
					var timer = Browser.window.setTimeout(function() {
						trace('Still waiting for the host MathJax-script; replace the tag if its load failed');
					}, hostWaitMs);
					stopRecovery = function() { Browser.window.clearTimeout(timer); };
				}
			}
		});
	}

	private static function loadMathJax() : Promise<Bool> {
		if (mathJaxReady != null) return mathJaxReady;
		var engine : Dynamic = untyped window.MathJax;
		var existing = Browser.document.getElementById('MathJax-script');
		var scriptReady : Promise<Dynamic>;
		if (engine != null && engine.startup != null && engine.startup.promise != null) {
			scriptReady = Promise.resolve(null);
		} else if (existing != null && existing.tagName == 'SCRIPT') {
			scriptReady = waitForHostScript(cast existing);
		} else {
			scriptReady = Util.loadJS('https://cdn.jsdelivr.net/npm/mathjax@3.2.2/es5/tex-chtml.js', 'MathJax-script',
				'sha384-AHAnt9ZhGeHIrydA1Kp1L7FN+2UosbF7RQg6C+9Is/a7kDpQ1684C2iH2VWil6r4');
		}
		mathJaxReady = scriptReady.then(function(_) {
			return untyped window.MathJax.startup.promise;
		}).then(function(_) {
			if (untyped window.MathJax.tex2chtmlPromise == null) throw 'MathJax CHTML is unavailable';
			var mathjaxStyle : Dynamic = Browser.document.createElement('style');
			mathjaxStyle.type = 'text/css';
			var css = '.mathJax-nativeWidget * {position: unset;} ' +
				'mjx-container[display="true"] {margin: 0 ! important} ';
			mathjaxStyle.appendChild(Browser.document.createTextNode(css));
			Browser.document.head.appendChild(mathjaxStyle);
			Browser.document.removeEventListener('error', rememberHostFailure, true);
			hostScriptAtStartup = null;
			hostFailure = null;
			loaded = true;
			return true;
		}).catchError(function(error) {
			mathJaxReady = null;
			trace('MathJax initialization failed: ' + error);
			return false;
		});
		return mathJaxReady;
	}

	public static function updateMathJaxClip(clip: Dynamic, latex: String) : Void {
		if (clip.destroyed || clip.nativeWidget == null) return;
		var mathClip : MathJaxClip = clip;
		if (mathClip.pendingLaTeX != null) {
			mathClip.pendingLaTeX = latex;
			return;
		}
		if (!loaded) {
			mathClip.queueRender(latex);
			return;
		}
		if (untyped __js__("typeof window['MathJax'] != 'undefined'") && clip.nativeWidget != null) {
			var output = clip.nativeWidget;
			output.innerHTML = '';
			untyped __js__ ("window['MathJax'].texReset()");
			var options = untyped __js__ ("window['MathJax'].getMetricsFor(output)");
			untyped __js__ ("MathJax.tex2chtmlPromise(latex, options).then(function (node) {
				if (clip.destroyed || clip.nativeWidget !== output) return;
				output.appendChild(node);
				window['MathJax'].startup.document.clear();
				window['MathJax'].startup.document.updateDocument();
				setTimeout(function() {
					if (!clip.destroyed && clip.nativeWidget === output) clip.updateMathJaxSize();
				}, 0);
			})");
			output.classList.add("mathJax-nativeWidget");
		}
	};

	public function updateMathJaxSize() : Void {
		var fs0 = Browser.document.createElement('span');
		fs0.appendChild(Browser.document.createTextNode('X'));
		fs0.style.fontSize = '0';
		fs0.style.visibility = 'hidden';
		nativeWidget.style.display = 'flex';
		nativeWidget.style.alignItems = 'baseline';
		nativeWidget.appendChild(fs0);
		var bbox = nativeWidget.getBoundingClientRect();
		setWidth(bbox.width);
		setHeight(bbox.height);
		var baseLine = fs0.getBoundingClientRect().top - bbox.top;
		//nativeWidget.style.display = null;
		//fs0.remove();

		DisplayObjectHelper.emitEvent(
			this,
			'mathexprresize',
			{
				width  : DisplayObjectHelper.getWidth(this),
				height : DisplayObjectHelper.getHeight(this),
				baseline : baseLine
			}
		);
	};
}
