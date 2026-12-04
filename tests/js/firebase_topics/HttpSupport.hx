// Substitute only the transport; the test calls the real notification native.
@:native("topicTransport")
extern class HttpSupport {
    static function httpRequest(url : String, post : Bool, headers : Array<Array<String>>, params : Array<Array<String>>,
        onData : String->Void, onError : String->Void, onStatus : Int->Void) : Void;
}
