import Errors;

import js.node.Http;
import js.node.Https;
import js.node.net.Server;
import js.node.http.IncomingMessage;
import js.node.http.ServerResponse;
import js.node.Fs;
import haxe.extern.EitherType;

@:jsRequire("buffer", "constants")
private extern class BufferConstants {
	static var MAX_STRING_LENGTH(default, never) : Int;
}

class HttpServerSupport {

	public static function createHttpServerNative(
		port : Int,
		isHttps : Bool,
		pfxPath : String,
		pfxPassword : String,
		?onOpen : Void -> Void,
		?onOpenError : String -> Void,
		?onMessage : String ->
					String ->
					String ->
					Array<Array<String>> ->
					(String->String->Null<Void->Void>->Void) ->
					(String->EitherType<String, Array<String>>->Void) ->
					(Int->Void) ->
					Void
	) : Server {

		#if flow_nodejs
			var onRequest : IncomingMessage->ServerResponse->Void =
				function (request, response) {
					// The WebSocket server uses this listener only for ordinary HTTP requests.
					if (onMessage == null) {
						response.statusCode = 426;
						response.setHeader("Upgrade", "websocket");
						response.setHeader("Connection", "Upgrade");
						response.end("");
						return;
					}
					var body : Null<String> = "";
					request.setEncoding("utf8");
					request.on('data', function(chunk : String) {
						if (body == null) return;
						if (chunk.length > BufferConstants.MAX_STRING_LENGTH - body.length) {
							body = null;
							response.statusCode = 413;
							response.end("");
						} else {
							body += chunk;
						}
					});
					request.on('error', function(_) {
						body = null;
						response.destroy();
					});
					request.once('end', function() {
						if (body == null) return;
						var text = body;
						body = null;
						var raw = request.rawHeaders;
						var headers = [for (i in 0...Std.int(raw.length / 2)) [raw[2 * i], raw[2 * i + 1]]];
						onMessage(request.url, text, request.method, headers, response.end, response.setHeader,
							function(status) { response.statusCode = status; });
					});
				}

			try {
				var server : Server = if (isHttps) {
					Https.createServer({ pfx: Fs.readFileSync(pfxPath), passphrase: pfxPassword }, onRequest);
				} else {
					Http.createServer(onRequest);
				}
				if (onOpenError == null) {
					server.listen(port, onOpen);
				} else {
					var onError = function(error : js.lib.Error) { onOpenError(error.message); };
					server.once('error', onError);
					server.listen(port, function() {
						server.removeListener('error', onError);
						if (onOpen != null) onOpen();
					});
				}
				return server;
			} catch (error : Dynamic) {
				if (onOpenError == null) throw error;
				onOpenError(Std.string(error));
				return null;
			}
		#else
			reportInvalidInvocation();
			return null;
		#end
	}

	public static function closeHttpServerNative(server : Server) : Void {
		if (server != null) server.close();
	}

	static function reportInvalidInvocation() : Void {
		Errors.report("WebSocket server is not supported on this platform.");
	}
}
