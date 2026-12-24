// The loader tests need a real DOM node, not the rest of the graphics runtime.
class NativeWidgetClip {
    public var nativeWidget : js.html.Element;
    public var isNativeWidget : Bool;
    public var resizes = 0;
    public function new() {}
    public function createNativeWidget() {
        nativeWidget = js.Browser.document.createDivElement();
        js.Browser.document.body.appendChild(nativeWidget);
    }
    public function setWidth(width : Float) {}
    public function setHeight(height : Float) {}
    public function destroy(?options : haxe.extern.EitherType<Bool, pixi.core.display.DisplayObject.DestroyOptions>) {
        // Pixi destroys children recursively without Native.deleteNative's flag or widget cleanup.
        nativeWidget.remove();
    }
}
