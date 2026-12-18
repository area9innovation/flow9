#if js
#if (flow_nodejs || nwjs)
import js.node.Crypto as NodeCrypto;
#end
#end

class Crypto {
	public static function encodeSHA256(input : String, callback : String -> Void) : Void {
		#if (js && (flow_nodejs || nwjs))
		// Node.js implementation using built-in crypto module
		var result : String;
		try {
			var hash = NodeCrypto.createHash('sha256');
			hash.update(input, 'utf8');
			result = hash.digest('hex');
		} catch (e : Dynamic) {
			result = "Error: " + Std.string(e);
		}
		callback(result);
		#elseif js
		// Browser implementation using Web Crypto API
		var promise : js.lib.Promise<Dynamic>;
		try {
			var crypto = js.Browser.window.crypto;
			if (crypto == null || crypto.subtle == null) throw "Web Crypto API not available";
			var data = new js.html.TextEncoder().encode(input);
			promise = crypto.subtle.digest('SHA-256', data);
		} catch (e : Dynamic) {
			callback("Error: " + Std.string(e));
			return;
		}
		promise.then(function(buffer) {
			var bytes = new js.lib.Uint8Array(buffer);
			var digits = "0123456789abcdef";
			var hex = "";
			for (i in 0...bytes.length) {
				var b = bytes[i];
				hex += digits.charAt(b >> 4);
				hex += digits.charAt(b & 15);
			}
			return hex;
		}).then(callback, function(e) { callback("Error: " + Std.string(e)); });
		#else
		// Fallback for other platforms
		callback("Error: SHA256 not implemented for this platform");
		#end
	}

	public static function randomUUID() : String {
		var crypto = untyped __js__("window.crypto");
		try {
			return crypto.randomUUID();
		} catch (e : Dynamic) {
			untyped console.warn("Crypto.randomUUID() not supported : " + e);
			return "";
		}
	}
}
