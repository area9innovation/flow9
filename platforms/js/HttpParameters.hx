// HTTP fields arrive as decoded, ordered pairs. Never turn them into a map.
class HttpParameters {
	static var needsEncoding = new js.lib.RegExp("[^A-Za-z0-9_.!~*'()-]");

	static function component(s : String) : String {
		if (s.length <= 256) return needsEncoding.test(s) ? StringTools.urlEncode(s) : s;
		// A long unescaped prefix may be copied as-is. The first non-ASCII
		// code unit (including any surrogate) always goes to encodeURIComponent.
		var at : Int = untyped s.search(needsEncoding);
		return at < 0 ? s : s.substring(0, at) + StringTools.urlEncode(s.substring(at));
	}

	#if (flow_nodejs || nwjs)
	// Borrow a bounded buffer only during synchronous encoding. A nested call
	// cannot see partial bytes, and only a cleared buffer is returned.
	static inline var capacity = 2048;
	static var scratch : js.node.Buffer;
	static var unreserved = {
		var table = new js.html.Uint8Array(128);
		for (i in 0...128) if (!needsEncoding.test(String.fromCharCode(i))) table[i] = 1;
		table;
	};

	// Native URI encoding has a lower startup cost. Amortize compilation of the
	// byte loop over sustained traffic only.
	static var coldFields = 32768;

	static function flush(buf : js.node.Buffer, pos : Int) : String {
		var chunk = buf.toString("latin1", 0, pos);
		// Clear just the written bytes, without Buffer.fill's encoding dispatch.
		js.Syntax.code("Uint8Array.prototype.fill.call({0}, 0, 0, {1})", buf, pos);
		return chunk;
	}

	static function encodeBuffered(params : Array<Array<String>>) : String {
		var result = "";
		var buf = scratch == null ? js.node.Buffer.alloc(capacity) : scratch;
		scratch = null;
		var pos = 0;
		var hex = "0123456789ABCDEF";
		// Keep the writer local so it shares the buffer and cursor without
		// emitting a separate hot function alongside the inlined copies.
		inline function write(s : String) : Void {
			for (i in 0...s.length) {
				var c = StringTools.fastCodeAt(s, i);
				if (c < 128 && unreserved[c] != 0) {
					buf[pos++] = c;
					continue;
				}
				if (c >= 0xD800 && c <= 0xDFFF) {
					// Let encodeURIComponent handle pairs and reject malformed UTF-16.
					pos += buf.write(StringTools.urlEncode(s.substring(i)), pos);
					break;
				}
				// Emit the leading UTF-8 byte, then one byte per remaining six bits.
				var shift = c < 128 ? 0 : (c < 0x800 ? 6 : 12);
				var b = shift == 0 ? c : (shift == 6 ? 0xC0 : 0xE0) | (c >> shift);
				while (true) {
					buf[pos++] = '%'.code;
					buf[pos++] = StringTools.fastCodeAt(hex, b >> 4);
					buf[pos++] = StringTools.fastCodeAt(hex, b & 15);
					if (shift == 0) break;
					shift -= 6;
					b = 0x80 | ((c >> shift) & 63);
				}
			}
		}

		for (i in 0...params.length) {
			var p = params[i];
			var name = p[0];
			var value = p[1];
			var length = name.length + value.length;
			// Reserve nine bytes per UTF-16 unit (three escaped bytes), plus '&' and '='.
			if (pos != 0 && (length > 64 || pos + 9 * length + 2 > capacity)) {
				result += flush(buf, pos);
				pos = 0;
			}
			if (length > 64) {
				result += (i == 0 ? "" : "&") + component(name) + "=" + component(value);
				continue;
			}
			if (i != 0) buf[pos++] = '&'.code;
			write(name);
			buf[pos++] = '='.code;
			write(value);
		}
		if (pos != 0) result += flush(buf, pos);
		scratch = buf;
		return result;
	}
	#end

	public static function encode(params : Array<Array<String>>) : String {
		if (params.length == 0) return "";
		#if (flow_nodejs || nwjs)
		if (params.length > 4) {
			if (coldFields <= 0) return encodeBuffered(params);
			coldFields -= params.length;
		}
		var result = "";
		for (p in params) {
			if (result != "") result += "&";
			result += component(p[0]) + "=" + component(p[1]);
		}
		return result;
		#else
		var parts = new Array<String>();
		parts.resize(params.length * 4 - 1);
		var i = 0;
		for (p in params) {
			if (i != 0) parts[i++] = "&";
			parts[i++] = component(p[0]);
			parts[i++] = "=";
			parts[i++] = component(p[1]);
		}
		return parts.join("");
		#end
	}
}
