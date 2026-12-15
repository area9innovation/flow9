// HTTP fields arrive as decoded, ordered pairs. Never turn them into a map.
class HttpParameters {
	static var needsEncoding = new js.lib.RegExp("[^A-Za-z0-9_.!~*'()-]");

	static inline function component(s : String) : String {
		#if !(flow_nodejs || nwjs)
		// Keep a long unescaped prefix intact. The first non-ASCII unit, including
		// the start of any surrogate pair, always goes through encodeURIComponent.
		if (s.length > 256) {
			var at : Int = untyped s.search(needsEncoding);
			if (at < 0) return s;
			if (at == 0) return StringTools.urlEncode(s);
			return s.substring(0, at) + StringTools.urlEncode(s.substring(at));
		}
		#end
		return needsEncoding.test(s) ? StringTools.urlEncode(s) : s;
	}

	#if (flow_nodejs || nwjs)
	// A synchronous writer borrows one bounded buffer. Only the resulting string
	// reaches the transport. Re-entry or an exception can't reuse a partial form.
	static inline var capacity = 4096;
	// Native URI encoding has a lower startup cost. Only compile the byte loops
	// for sustained workloads, where the avoided allocations amortize their JIT cost.
	static var coldFields = 32768;
	static var scratch : js.node.Buffer;
	static var unreserved = {
		var table = new js.html.Uint8Array(128);
		for (i in 0...128) if (!needsEncoding.test(String.fromCharCode(i))) table[i] = 1;
		table;
	};

	static inline function escapeByte(buf : js.node.Buffer, pos : Int, b : Int) : Int {
		var hex = "0123456789ABCDEF";
		buf[pos++] = '%'.code;
		buf[pos++] = StringTools.fastCodeAt(hex, b >> 4);
		buf[pos++] = StringTools.fastCodeAt(hex, b & 15);
		return pos;
	}

	static function writeEscaped(buf : js.node.Buffer, pos : Int, s : String, start : Int) : Int {
		for (i in start...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (c < 128) {
				if (unreserved[c] != 0) buf[pos++] = c;
				else pos = escapeByte(buf, pos, c);
			} else if (c < 0x800) {
				pos = escapeByte(buf, pos, 0xC0 | (c >> 6));
				pos = escapeByte(buf, pos, 0x80 | (c & 63));
			} else if (c >= 0xD800 && c <= 0xDFFF) {
				// Let encodeURIComponent handle pairs and reject malformed UTF-16.
				return pos + buf.write(StringTools.urlEncode(s.substring(i)), pos);
			} else {
				pos = escapeByte(buf, pos, 0xE0 | (c >> 12));
				pos = escapeByte(buf, pos, 0x80 | ((c >> 6) & 63));
				pos = escapeByte(buf, pos, 0x80 | (c & 63));
			}
		}
		return pos;
	}

	static function write(buf : js.node.Buffer, pos : Int, s : String) : Int {
		for (i in 0...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (c >= 128 || unreserved[c] == 0) return writeEscaped(buf, pos, s, i);
			buf[pos++] = c;
		}
		return pos;
	}

	static function encodeBuffered(params : Array<Array<String>>) : String {
		var result = "";
		var buf = scratch == null ? js.node.Buffer.alloc(capacity) : scratch;
		scratch = null;
		var pos = 0;
		for (i in 0...params.length) {
			var p = params[i];
			var name = p[0];
			var value = p[1];
			var length = name.length + value.length;
			// For long fields the native string scan is cheaper than copying each byte.
			// Reserve nine ASCII bytes per UTF-16 unit (three escaped bytes), plus '&' and '='.
			if (pos != 0 && (length > 64 || pos + 9 * length + 2 > capacity)) {
				result += buf.toString("latin1", 0, pos);
				buf.fill(0, 0, pos);
				pos = 0;
			}
			if (length > 64) {
				result += (i == 0 ? "" : "&") + component(name) + "=" + component(value);
				continue;
			}
			if (i != 0) buf[pos++] = '&'.code;
			pos = write(buf, pos, name);
			buf[pos++] = '='.code;
			pos = write(buf, pos, value);
		}
		if (pos != 0) {
			result += buf.toString("latin1", 0, pos);
			buf.fill(0, 0, pos);
		}
		scratch = buf;
		return result;
	}
	#else
	static function encodeJoined(params : Array<Array<String>>) : String {
		// Join once rather than building a tree of intermediate strings.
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
	}
	#end

	public static function encode(params : Array<Array<String>>) : String {
		if (params.length == 0) return "";
		// Tiny forms don't recover the fixed cost of a buffer or join array.
		if (params.length > 4) {
			#if (flow_nodejs || nwjs)
			if (coldFields <= 0) return encodeBuffered(params);
			coldFields -= params.length;
			#else
			return encodeJoined(params);
			#end
		}
		var result = "";
		for (p in params) {
			if (result != "") result += "&";
			result += component(p[0]) + "=" + component(p[1]);
		}
		return result;
	}
}
