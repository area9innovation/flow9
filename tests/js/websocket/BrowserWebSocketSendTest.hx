import js.html.WebSocket;

// From the repository root, compile and run without opening a connection:
// haxe -cp platforms/js -cp tests/js/websocket -main BrowserWebSocketSendTest -js websocket-test.js
// node websocket-test.js
class BrowserWebSocketSendTest {
	static function checkSend(socket : RecordingSocket, message : String, shouldSend : Bool) {
		var before = socket.messages.length;
		var queued = WebSocketSupport.send(socket, message);
		var forwarded = socket.messages.slice(before);
		if (queued != shouldSend || forwarded.length != (shouldSend ? 1 : 0) ||
			(shouldSend && forwarded[0] != message)) {
			throw 'For "$message", send returned $queued and forwarded $forwarded';
		}
	}

	static function main() {
		var socket = new RecordingSocket();
		checkSend(socket, "while connecting", false);
		socket.readyState = WebSocket.OPEN;
		checkSend(socket, "while open", true);
		WebSocketSupport.close(socket, 1000, "finished");
		checkSend(socket, "immediately after close", false);
		socket.readyState = WebSocket.CLOSED;
		checkSend(socket, "when closed", false);
	}
}

private class RecordingSocket {
	public var readyState = WebSocket.CONNECTING;
	public var messages : Array<String> = [];
	public function new() {}
	public function send(message : String) { messages.push(message); }
	public function close(code : Int, reason : String) { readyState = WebSocket.CLOSING; }
}
