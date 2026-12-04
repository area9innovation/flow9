import js.Browser;
import js.lib.Promise;

class MathJaxClip extends NativeWidgetClip {

	private static var mathJaxReady : Promise<Bool>;
	private static var loaded = false;
	private static var failedHostScript : js.html.ScriptElement;
	private static var hostScriptAtStartup : js.html.Element;
	private var pendingLaTeX : Null<String>;

	public static function __init__() {
		if (untyped __js__("typeof document !== 'undefined'")) {
			hostScriptAtStartup = Browser.document.getElementById('MathJax-script');
			// Resource errors do not bubble. Remember errors even before the first clip.
			Browser.document.addEventListener('error', function(event) {
				var script : js.html.ScriptElement = cast event.target;
				if (script.tagName == 'SCRIPT' && script.id == 'MathJax-script') failedHostScript = script;
			}, true);
		}
	}

	public function new(laTeX : String) {
		super();
		if (nativeWidget == null) {
			isNativeWidget = true;
			createNativeWidget();
		}
		updateMathJaxClip(this, laTeX);
	} 

	private static function waitForHostScript(original : js.html.ScriptElement) : Promise<Dynamic> {
		return new Promise(function(resolve, reject) {
			var current = original;
			var stopRecovery = function() {};
			var stopWatchingHost = function() {};
			function finish(event : js.html.Event) {
				var engine : Dynamic = untyped window.MathJax;
				var ready = engine != null && engine.startup != null && engine.startup.promise != null;
				if (!ready && event.target != current) return;
				stopRecovery();
				stopWatchingHost();
				original.removeEventListener('load', finish);
				original.removeEventListener('error', finish);
				current.removeEventListener('load', finish);
				current.removeEventListener('error', finish);
				if (ready) {
					failedHostScript = null;
					resolve(null);
				} else {
					failedHostScript = current;
					reject('Host MathJax script did not initialize');
				}
			}
			function retry(_) {
				stopRecovery();
				if (Browser.document.getElementById('MathJax-script') != original) return;
				current = Browser.document.createScriptElement();
				for (attribute in original.attributes) current.setAttribute(attribute.name, attribute.value);
				if (untyped original.nonce) untyped current.nonce = original.nonce;
				current.addEventListener('load', finish);
				current.addEventListener('error', finish);
				original.parentNode.replaceChild(current, original);
			}
			original.addEventListener('load', finish);
			original.addEventListener('error', finish);
			// A host can retry a script whose error happened before Flow started.
			// Adopt its replacement instead of executing another copy ourselves.
			function hostReplaced(event : js.html.Event) {
				var script : js.html.ScriptElement = cast event.target;
				if (script != current && script != original && script.tagName == 'SCRIPT' &&
					script.id == 'MathJax-script' && script == Browser.document.getElementById(script.id)) {
					current = script;
					finish(event);
				}
			}
			Browser.document.addEventListener('load', hostReplaced, true);
			Browser.document.addEventListener('error', hostReplaced, true);
			stopWatchingHost = function() {
				Browser.document.removeEventListener('load', hostReplaced, true);
				Browser.document.removeEventListener('error', hostReplaced, true);
			};
			if (original == failedHostScript) {
				retry(null);
			} else if (original == hostScriptAtStartup) {
				// If the document is still loading, its load event waits for these
				// existing scripts. Afterwards there is no such completion signal.
				if (Browser.document.readyState != 'complete') {
					Browser.window.addEventListener('load', retry);
					stopRecovery = function() { Browser.window.removeEventListener('load', retry); };
				} else {
					// Elapsed time cannot tell a failed script from a slow one. A late
					// load (or the host's own replacement) must still wake all live clips.
					var timer = Browser.window.setTimeout(function() {
						trace('Still waiting for the host MathJax-script; replace the tag if its load failed');
					}, 30000);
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
			mathClip.pendingLaTeX = latex;
			loadMathJax().then(function(ready) {
				var latest = mathClip.pendingLaTeX;
				mathClip.pendingLaTeX = null;
				if (ready) updateMathJaxClip(clip, latest);
			});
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
