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
		try {
			#if (flow_nodejs || nwjs)
			var crypto = NodeCrypto;
			#else
			var crypto = js.Browser.window.crypto;
			#end
			if (untyped crypto.randomUUID != null) {
				try {
					return untyped crypto.randomUUID();
				} catch (e : Dynamic) {
					// The platform may still provide random bytes.
				}
			}

			#if (flow_nodejs || nwjs)
			var bytes = NodeCrypto.randomBytes(16);
			#else
			var bytes = new js.lib.Uint8Array(16);
			crypto.getRandomValues(bytes);
			#end
			bytes[6] = (bytes[6] & 0x0f) | 0x40;
			bytes[8] = (bytes[8] & 0x3f) | 0x80;
			var uuid = new StringBuf();
			for (i in 0...16) {
				if (i == 4 || i == 6 || i == 8 || i == 10) uuid.add("-");
				uuid.add(StringTools.hex(bytes[i], 2).toLowerCase());
			}
			return uuid.toString();
		} catch (e : Dynamic) {
			untyped console.warn("Crypto.randomUUID() not supported : " + e);
			return "";
		}
	}
}
