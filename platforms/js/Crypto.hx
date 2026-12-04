#if js
#if (flow_nodejs || nwjs)
import js.node.Crypto as NodeCrypto;
#end
#end

class Crypto {
	public static function encodeSHA256(input : String, callback : String -> Void) : Void {
		#if (js && (flow_nodejs || nwjs))
		// Node.js implementation using built-in crypto module
		try {
			var crypto = NodeCrypto;
			var hash = crypto.createHash('sha256');
			hash.update(input, 'utf8');
			var result = hash.digest('hex');
			callback(result);
		} catch (e : Dynamic) {
			callback("Error: " + Std.string(e));
		}
		#elseif js
		// Browser implementation using Web Crypto API
		try {
			// Check if crypto.subtle is available
			var crypto = untyped __js__("window.crypto");
			if (crypto == null || crypto.subtle == null) {
				callback("Error: Web Crypto API not available");
				return;
			}

			// Convert string to UTF-8 bytes
			var encoder = untyped __js__("new TextEncoder()");
			var data = encoder.encode(input);

			// Use Web Crypto API to compute SHA-256
			var promise = crypto.subtle.digest('SHA-256', data);

			untyped __js__("
				promise.then(function(hashBuffer) {
					// Convert ArrayBuffer to hex string
					var hashArray = new Uint8Array(hashBuffer);
					var hashHex = '';

					for (var i = 0; i < hashArray.length; i++) {
						var hex = hashArray[i].toString(16).padStart(2, '0');
						hashHex += hex;
					}

					callback(hashHex);
				}).catch(function(error) {
					callback('Error: ' + error.toString());
				});
			");
		} catch (e : Dynamic) {
			callback("Error: " + Std.string(e));
		}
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
