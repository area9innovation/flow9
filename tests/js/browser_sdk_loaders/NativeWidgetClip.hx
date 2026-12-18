// The loader tests need a real DOM node, not the rest of the graphics runtime.
class NativeWidgetClip {
    public var nativeWidget : js.html.Element;
    public var isNativeWidget : Bool;
    public var destroyed = false;
    public var resizes = 0;
    public function new() {}
    public function createNativeWidget() {
        nativeWidget = js.Browser.document.createDivElement();
        js.Browser.document.body.appendChild(nativeWidget);
    }
    public function setWidth(width : Float) {}
    public function setHeight(height : Float) {}
    public function once(name : String, fn : Void -> Void) {
        nativeWidget.addEventListener(name, fn, {once: true});
    }
    public function off(name : String, fn : Void -> Void) {
        if (nativeWidget != null) nativeWidget.removeEventListener(name, fn);
    }
    public function destroy(?options : haxe.extern.EitherType<Bool, pixi.core.display.DisplayObject.DestroyOptions>) {
        destroyed = true;
        nativeWidget.remove();
        nativeWidget = null;
    }
}
