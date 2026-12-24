class DisplayObjectHelper {
    public static function emitEvent(clip : Dynamic, name : String, event : Dynamic) {
        if (name == 'mathexprresize') clip.resizes++;
    }
    public static function getWidth(clip : Dynamic) : Float { return 1; }
    public static function getHeight(clip : Dynamic) : Float { return 1; }
}
