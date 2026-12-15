import js.html.Uint8Array;

class HttpCustom extends haxe.Http {
	#if (js && !nwjs)
	var method : String;
	var availableMethods = ['GET', 'POST', 'DELETE', 'PATCH', 'PUT'];
	var arrayBufferEncodings = ['wtf8', 'byte'];
	var defaultEncodings = ['auto', 'utf8'];
	var loadedLength = 0;
	var trackId : Int = 0;
	private static var trackedOrigin : String = null;
	private static var previousOrigin : String = null;

	var responseHeaders2 : Array<Array<String>>;

	public var onResponse : Int -> String -> Array<Array<String>> -> Void;

	// Passive connection quality monitoring via global JS objects read by Flow's checking_network.flow.
	// Zero overhead when disabled: all methods check window.__flowPendingRequests existence first.
	// Flow enables tracking by initializing globals via hostCall("eval", ...) when monitoring starts.
	//
	// __flowPendingRequests: {id: {startTime, firstByteTime, url}} — timing and endpoint path.
	//   Memory/performance safe: each entry ~80 bytes, deleted on completion/error/timeout.
	//   Typical size 1-5 entries. O(1) operations.
	//
	// __flowBwSamples: [{kbps, ms}] — per-request bandwidth and delay samples, recorded once on
	//   completion (readyState=4). kbps is measured over the TRANSFER PHASE only: from the first
	//   progress event (≈ responseStart, first body byte) to completion. This excludes DNS/TCP/TLS,
	//   server processing, and most main-thread jank — none of which are bandwidth, and all of which
	//   made fast links read as slow when the whole request lifetime was used. Size from
	//   Content-Length (compressed wire bytes) with fallback to responseText.length/byteLength.
	//   ms is the DELAY (time-to-first-byte: start → first progress event), NOT the transfer time —
	//   Flow judges ms as latency, so using transfer time would flag large healthy downloads as slow.
	//   Only large transfers (>= 64KB) with a transfer phase > 100ms are recorded — small responses
	//   are latency-bound and produce meaningless bandwidth; aborted requests are skipped entirely.
	//   Polled and cleared by Flow every 2s. Median resists outliers. Capped at 20 entries.

	private static function plainPath(url : String, start : Int) : Null<String> {
		var end = url.indexOf("?", start);
		var hash = url.indexOf("#", start);
		if (end < 0 || (hash >= 0 && hash < end)) end = hash;
		var path = start == 0 && end < 0 ? url : url.substring(start, end < 0 ? url.length : end);
		// Unescaped URI path characters are already normalized, except for whole
		// segments named . or .. (including at the end). Leave escapes to the browser.
		return untyped __js__("/[^a-zA-Z0-9_~.!$&'()*+,;=:@/-]|[/][.][.]?(?:[/]|$)/.test({0})", path) ? null : path;
	}

	private static inline function isAbsoluteHttp(url : String) : Bool {
		return StringTools.startsWith(url, "https://") || StringTools.startsWith(url, "http://");
	}

	private static inline function parseEndpoint(url : String, ?base : String) : Dynamic {
		return untyped __js__("window.URL && typeof window.URL.parse === 'function' ? window.URL.parse({0}, {1} || undefined) : null", url, base);
	}

	private static function endpointLabel(url : String) : String {
		if (url.charAt(0) == "/") {
			// A single leading slash keeps the current base's scheme. <base> can change.
			var base = js.Browser.document.baseURI;
			if (base != null && isAbsoluteHttp(base)) {
				if (url.charAt(1) != "/") {
					var path = plainPath(url, 0);
					if (path != null) return path;
				}
				var parsed = parseEndpoint(url, base);
				if (parsed != null) return parsed.pathname;
			}
		} else if (isAbsoluteHttp(url)) {
			// Remember only two browser-validated origins, never credentials or request data.
			var origin = trackedOrigin != null && StringTools.startsWith(url, trackedOrigin) ? trackedOrigin :
				previousOrigin != null && StringTools.startsWith(url, previousOrigin) ? previousOrigin : null;
			if (origin != null) {
				var path = plainPath(url, origin.length - 1);
				if (path != null) return path;
			}
			var parsed = parseEndpoint(url);
			if (parsed != null) {
				if (origin == null) {
					previousOrigin = trackedOrigin;
					trackedOrigin = parsed.origin + "/";
				}
				return parsed.pathname;
			}
		}
		// Other bases, document-relative URLs, invalid inputs and legacy browsers.
		var endpoint = js.Browser.document.createAnchorElement();
		endpoint.href = url;
		var protocol = endpoint.protocol;
		return protocol == "http:" || protocol == "https:" ? endpoint.pathname : protocol;
	}

	private function trackStart(url : String) : Void {
		untyped __js__("
			var p = window.__flowPendingRequests;
			if (p) {
				var id = ++window.__flowPendingRequestId;
				var label = {0};
				p[id] = {startTime: performance.now(), firstByteTime: 0, url: label};
				{1} = id;
			}
		", endpointLabel(url), trackId);
	}

	private function trackProgress() : Void {
		untyped __js__("
			var p = window.__flowPendingRequests;
			if (p) {
				var r = p[{0}];
				// Stamp the first-byte time (first body chunk, approx responseStart). trackEnd measures
				// the transfer phase from here, excluding TTFB and server processing.
				if (r && !r.firstByteTime) r.firstByteTime = performance.now();
			}
		", trackId);
	}

	private function trackEnd(aborted : Bool) : Void {
		untyped __js__("
			var p = window.__flowPendingRequests;
			if (p && p[{0}]) {
				var r = p[{0}];
				// Transfer phase: first byte to completion. Falls back to full request time when no
				// progress event fired (tiny/instant responses), which the size gate excludes anyway.
				var transferMs = r.firstByteTime ? (performance.now() - r.firstByteTime) : (performance.now() - r.startTime);
				// Latency (delay) is time-to-first-byte, NOT transfer time — Flow's isBadResults judges
				// the 'ms' field as delay. Using transferMs here would flag any large healthy download
				// as slow (delay > 2000ms). Falls back to transferMs only when first-byte is unknown.
				var ttfbMs = r.firstByteTime ? (r.firstByteTime - r.startTime) : transferMs;
				if (!{2}) {
					try {
						var x = {1};
						if (x) {
							var cl = x.getResponseHeader('Content-Length');
							var size = cl ? parseInt(cl, 10) : 0;
							if (!size) {
								var rt = x.responseType;
								if (!rt || rt === 'text' || rt === '') size = (x.responseText || '').length;
								else if (rt === 'arraybuffer' && x.response) size = x.response.byteLength;
								else if (x.response) size = x.response.length || 0;
							}
							// Only large transfers yield meaningful bandwidth — small responses are
							// latency-bound. 64KB over a >100ms transfer phase is the floor.
							if (size >= 65536 && transferMs > 100) {
								var a = window.__flowBwSamples;
								if (a) { a.push({kbps: size * 8 / transferMs, ms: ttfbMs}); if (a.length > 20) a.shift(); }
							}
						}
					} catch(e) {}
				}
				delete p[{0}];
			}
		", trackId, req, aborted);
	}

	public override function new( url : String, method : String ) {
		super(url);
		if(this.availableMethods.lastIndexOf(method) != -1) {
			this.method = method;
		} else {
			this.method = 'GET';
		}
	}

	public override function request(?post : Bool) {
		return this.requestExt(post, 'auto');
	}

	public function requestExt(post : Bool, responseEncoding : String) {
		var me = this;
		#if (haxe_ver >= "4.0.0")
			me.responseAsString = null;
		#else
			me.responseData = null;
		#end
		var r = me.req = js.Browser.createXMLHttpRequest();
		me.trackStart(url);

		if (responseEncoding == "auto") {
			var wtf8Flag = Util.getParameter("use_wtf8");
			if (wtf8Flag != null && wtf8Flag != "0") responseEncoding = "wtf8";
		} else if (this.arrayBufferEncodings.indexOf(responseEncoding) == -1 && this.defaultEncodings.indexOf(responseEncoding) == -1) {
			responseEncoding = "auto";
		}

		if (!Platform.isIE) {
			if (this.arrayBufferEncodings.indexOf(responseEncoding) != -1) {
				r.responseType = ARRAYBUFFER;
			} else {
				r.responseType = NONE;
			}
		}

		var encodedResponse = "";

		var onprogress = function(event) {
			me.loadedLength = event.loaded;
			me.trackProgress();
		}

		var onreadystatechange = function(v) {
			if( r.readyState != 4 )
				return;
			var s = try r.status catch( e : Dynamic ) null;
			if ( s != null && untyped __js__('"undefined" !== typeof window') ) {
				// If the request is local and we have data: assume a success (jQuery approach):
				var protocol = js.Browser.location.protocol.toLowerCase();
				var rlocalProtocol = ~/^(?:about|app|app-storage|.+-extension|file|res|widget):$/;
				var isLocal = rlocalProtocol.match( protocol );
				if ( isLocal ) {
					if (r.responseType == ARRAYBUFFER) s = encodedResponse != null ? 200 : 404;
					else s = r.responseText != null ? 200 : 404;
				}
			}
			if( s == untyped __js__("undefined") )
				s = null;
			if( s != null )
				me.onStatus(s);

			me.trackEnd(false);
			me.req = null;

			if (responseEncoding == "wtf8") {
				try {
					encodedResponse = decodeWtf8(new Uint8Array(r.response));
				} catch (e : Dynamic) {
					encodedResponse = null;
					Native.println("ERROR: parseUtf8Full reported: " + e);
				}
			} else if (responseEncoding == "byte") {
				try {
					encodedResponse = this.respone2bytesString(
						new Uint8Array(r.response),
						r.response.byteLength
					);
				} catch (e : Dynamic) {
					encodedResponse = null;
					Native.println("ERROR: parseBinary reported: " + e);
				}
			} else {
				// Ignore, we need no to decode content
			}

			#if (haxe_ver >= "4.0.0")
			if (r.responseType == ARRAYBUFFER) me.responseAsString = encodedResponse;
			else me.responseAsString = r.responseText;
			if (me.responseAsString == "" && me.loadedLength != 0) {
				Native.println("ERROR: JS cannot make string from response of length " + me.loadedLength);
			}
			#else
			if (r.responseType == ARRAYBUFFER) me.responseData = encodedResponse;
			else me.responseData = r.responseText;
			#end

			me.responseHeaders2 = HttpSupport.parseResponseHeaders(r.getAllResponseHeaders());

			me.onResponse(s, me.responseData, me.responseHeaders2);
		};
		if( async ) {
			r.onreadystatechange = onreadystatechange;
			r.onprogress = onprogress;
		}
		var uri = postData;
		if( uri != null && method == 'GET' )
			method = 'POST';
		else for( p in params ) {
			if( uri == null )
				uri = "";
			else
				uri += "&";
			#if (haxe_ver >= "4.0.0")
				uri += StringTools.urlEncode(p.name)+"="+StringTools.urlEncode(p.value);
			#else
				uri += StringTools.urlEncode(p.param)+"="+StringTools.urlEncode(p.value);
			#end
		}
		try {
			if( method != 'GET')
				r.open(method, url, async);
			else if( uri != null ) {
				var question = url.split("?").length <= 1;
				r.open("GET",url+(if( question ) "?" else "&")+uri,async);
				uri = null;
			} else
				r.open("GET",url,async);
			if (responseEncoding == "utf8") r.overrideMimeType("text/plain;charset=UTF-8");
		} catch( e : Dynamic ) {
			me.trackEnd(true);
			me.req = null;
			me.onError(e.toString());
			return;
		}

		if (Platform.isIE) {
			try {
				if (this.arrayBufferEncodings.indexOf(responseEncoding) != -1) {
					r.responseType = ARRAYBUFFER;
				} else {
					r.responseType = NONE;
				}
			} catch (e : Dynamic) {
				untyped console.log(e);
			}
		}

		// r.withCredentials = withCredentials;
		// Handled by HttpSupport.hx

		#if (haxe_ver >= "4.0.0")
			if( !Lambda.exists(headers, function(h) return h.name == "Content-Type") && method != 'GET')
				r.setRequestHeader("Content-Type","application/x-www-form-urlencoded");

			for( h in headers ) {
				try {
					r.setRequestHeader(h.name,h.value);
				} catch (e : Dynamic) {
					me.trackEnd(true);
					me.req = null;
					me.onResponse(0, e.toString(), []);
					return;
				}
			}
		#else
			if( !Lambda.exists(headers, function(h) return h.header == "Content-Type") && method != 'GET')
				r.setRequestHeader("Content-Type","application/x-www-form-urlencoded");

			for( h in headers ) {
				try {
					r.setRequestHeader(h.header,h.value);
				} catch (e : Dynamic) {
					me.trackEnd(true);
					me.req = null;
					me.onResponse(0, e.toString(), []);
					return;
				}
			}
		#end

		r.send(uri);
		if( !async )
			onreadystatechange(null);
	}

	public override function cancel() {
		if (this.req != null) {
			this.trackEnd(true);
			this.req.abort();
			this.req = null;
		}
	}

	private static function decodeWtf8(bytes : Uint8Array) : String {
		var out = new StringBuf();
		// Batch UTF-16 units to avoid building a chain of single-character strings.
		// Keep apply's argument count bounded, even for large responses.
		var units : Array<Int> = [];
		var i = 0;
		while (i < bytes.length) {
			if (units.length >= 4096) {
				out.add(untyped __js__("String.fromCharCode.apply(null, {0})", units));
				units = [];
			}
			var lead = bytes[i++];
			if (lead < 0x80) {
				units.push(lead);
				continue;
			}
			if (lead < 0xc2 || lead > 0xf4) {
				units.push(0xfffd);
				continue;
			}

			var count = lead < 0xe0 ? 1 : lead < 0xf0 ? 2 : 3;
			var code = lead & (0x7f >> (count + 1));
			// Require the shortest encoding and at most U+10FFFF. Unlike UTF-8,
			// WTF-8 also accepts the three-byte encodings of surrogate code units.
			var min = lead == 0xe0 ? 0xa0 : lead == 0xf0 ? 0x90 : 0x80;
			var max = lead == 0xf4 ? 0x8f : 0xbf;
			while (count > 0 && i < bytes.length && bytes[i] >= min && bytes[i] <= max) {
				code = (code << 6) | (bytes[i] & 0x3f);
				i++;
				count--;
				min = 0x80;
				max = 0xbf;
			}
			if (count != 0) code = 0xfffd;
			if (code > 0xffff) {
				code -= 0x10000;
				units.push(0xd800 | (code >> 10));
				code = 0xdc00 | (code & 0x3ff);
			}
			units.push(code);
		}
		out.add(untyped __js__("String.fromCharCode.apply(null, {0})", units));
		return out.toString();
	}

	private function respone2bytesString (str : Uint8Array, size : Int) : String {
		var out = "";

		for (i in 0...size) {
			out += String.fromCharCode(str[i]);
		}

		return out;
	}

	#end
}
