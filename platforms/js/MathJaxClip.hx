import js.Browser;
import js.lib.Promise;
import haxe.extern.EitherType;
import pixi.core.display.DisplayObject.DestroyOptions;

class MathJaxClip extends NativeWidgetClip {

	private static var mathJaxReady : Promise<Bool>;
	private static var loaded = false;
	private static var pending : js.lib.Map<MathJaxClip, String>;
	private var disposed = false;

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
		if (pending == null) {
			pending = new js.lib.Map();
			loadMathJax().then(flushPending);
		}
		pending.set(this, laTeX);
	}

	private static function flushPending(ready : Bool) : Void {
		var batch = pending;
		pending = null;
		if (!ready) return;
		batch.forEach(function(latest, clip, _) {
			// A synchronous engine error must not strand the rest of the batch.
			try updateMathJaxClip(clip, latest) catch (error : Dynamic) {
				trace('MathJax rendering failed: ' + error);
			}
		});
	}

	public override function destroy(?options : EitherType<Bool, DestroyOptions>) : Void {
		// Pixi can destroy a child without Native.deleteNative setting its destroyed flag.
		disposed = true;
		if (pending != null) pending.delete(this);
		super.destroy(options);
	}

	private static function loadMathJax() : Promise<Bool> {
		if (mathJaxReady != null) return mathJaxReady;
		var engine : Dynamic = untyped window.MathJax;
		var existing = Browser.document.getElementById('MathJax-script');
		var scriptReady : Promise<Dynamic>;
		if (engine != null && engine.startup != null && engine.startup.promise != null) {
			scriptReady = Promise.resolve(null);
		} else if (existing != null && existing.tagName == 'SCRIPT') {
			scriptReady = new Promise(function(resolve, reject) {
				function finish(event : js.html.Event) {
					existing.removeEventListener('load', finish);
					existing.removeEventListener('error', finish);
					if (event.type == 'load') resolve(null); else reject('Host MathJax script failed');
				}
				existing.addEventListener('load', finish);
				existing.addEventListener('error', finish);
			});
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
		if (clip.disposed || clip.destroyed || clip.nativeWidget == null) return;
		if (!loaded || (pending != null && pending.has(clip))) {
			clip.queueRender(latex);
			return;
		}
		if (untyped __js__("typeof window['MathJax'] != 'undefined'") && clip.nativeWidget != null) {
			var output = clip.nativeWidget;
			output.innerHTML = '';
			untyped __js__ ("window['MathJax'].texReset()");
			var options = untyped __js__ ("window['MathJax'].getMetricsFor(output)");
			untyped __js__ ("MathJax.tex2chtmlPromise(latex, options).then(function (node) {
				if (clip.disposed || clip.destroyed || clip.nativeWidget !== output) return;
				output.appendChild(node);
				window['MathJax'].startup.document.clear();
				window['MathJax'].startup.document.updateDocument();
				setTimeout(function() {
					if (!clip.disposed && !clip.destroyed && clip.nativeWidget === output) clip.updateMathJaxSize();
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
