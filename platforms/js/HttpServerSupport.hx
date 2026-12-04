import Errors;

import js.node.Http;
import js.node.Https;
import js.node.net.Server;
import js.node.http.IncomingMessage;
import js.node.http.ServerResponse;
import js.node.Fs;
import js.node.StringDecoder;
import js.node.buffer.Buffer;
import haxe.extern.EitherType;

@:jsRequire("buffer", "constants")
private extern class BufferConstants {
	static var MAX_STRING_LENGTH(default, never) : Int;
}

class HttpServerSupport {
	#if flow_nodejs
	static function requestBodyByteLimit() : Float {
		var setting = js.Node.process.env.get("FLOW_NODE_HTTP_MAX_BODY_BYTES");
		if (setting == null) return Math.POSITIVE_INFINITY;
		var limit = Std.parseFloat(setting);
		if (!~/^[0-9]+$/.match(setting) || !js.Syntax.code("Number.isSafeInteger({0})", limit))
			throw new js.lib.Error("FLOW_NODE_HTTP_MAX_BODY_BYTES must be a non-negative safe integer in decimal bytes");
		return limit;
	}

	static function readRequestBody(request : IncomingMessage, response : ServerResponse,
		remainingBytes : Float, onBody : String -> Void) : Void {
		var decoder = new StringDecoder("utf8");
		var body : Null<String> = "";
		function reject() {
			body = null;
			response.statusCode = 413;
			response.end("");
		}
		function append(text : String) {
			if (text.length > BufferConstants.MAX_STRING_LENGTH - body.length) {
				reject();
				return false;
			}
			body += text;
			return true;
		}
		request.on('data', function(chunk : Buffer) {
			if (body == null) return;
			if (chunk.length > remainingBytes) {
				reject();
				return;
			}
			remainingBytes -= chunk.length;
			append(decoder.write(chunk));
		});
		request.on('error', function(_) {
			body = null;
			response.destroy();
		});
		request.once('end', function() {
			if (body == null || !append(decoder.end())) return;
			var text = body;
			body = null;
			onBody(text);
		});
	}
	#end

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
			var byteLimit = Math.POSITIVE_INFINITY;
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
					readRequestBody(request, response, byteLimit, function(text) {
						var raw = request.rawHeaders;
						var headers = [for (i in 0...Std.int(raw.length / 2)) [raw[2 * i], raw[2 * i + 1]]];
						onMessage(request.url, text, request.method, headers, response.end, response.setHeader,
							function(status) { response.statusCode = status; });
					});
				}

			try {
				if (onMessage != null) byteLimit = requestBodyByteLimit();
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
