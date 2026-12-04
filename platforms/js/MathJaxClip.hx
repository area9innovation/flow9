import js.Browser;
import js.lib.Promise;

class MathJaxClip extends NativeWidgetClip {

	private static var mathJaxReady : Promise<Bool>;
	private static var loaded = false;
	private static var failedHostScript : js.html.ScriptElement;
	private var pendingLaTeX : Null<String>;

	public function new(laTeX : String) {
		super();
		if (nativeWidget == null) {
			isNativeWidget = true;
			createNativeWidget();
		}
		updateMathJaxClip(this, laTeX);
	} 

	private static function waitForHostScript(script : js.html.ScriptElement) : Promise<Dynamic> {
		var previous = script;
		if (script == failedHostScript) {
			// Retain the host's URL, nonce, integrity and other script attributes on retry.
			script = Browser.document.createScriptElement();
			for (attribute in previous.attributes) script.setAttribute(attribute.name, attribute.value);
			if (untyped previous.nonce) untyped script.nonce = previous.nonce;
		}
		return new Promise(function(resolve, reject) {
			var timeout = 0;
			function finish(_) {
				Browser.window.clearTimeout(timeout);
				script.removeEventListener('load', finish);
				script.removeEventListener('error', finish);
				Browser.window.removeEventListener('load', finish);
				var engine : Dynamic = untyped window.MathJax;
				if (engine != null && engine.startup != null && engine.startup.promise != null) {
					failedHostScript = null;
					resolve(null);
				} else {
					failedHostScript = script;
					reject('Host MathJax script did not initialize');
				}
			}
			script.addEventListener('load', finish);
			script.addEventListener('error', finish);
			// A tag may already have emitted error before Flow saw it. Window load
			// covers parser-inserted scripts; bound the late-insertion case too.
			if (script != previous) {
				previous.parentNode.replaceChild(script, previous);
			} else if (Browser.document.readyState != 'complete') {
				Browser.window.addEventListener('load', finish);
			} else {
				timeout = Browser.window.setTimeout(function() { finish(null); }, 30000);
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
				output.appendChild(node);
				window['MathJax'].startup.document.clear();
				window['MathJax'].startup.document.updateDocument();
				setTimeout(function() {
					clip.updateMathJaxSize();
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
