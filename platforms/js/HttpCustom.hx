import js.html.Uint8Array;

class HttpCustom extends haxe.Http {
	#if (js && !nwjs)
	var method : String;
	var availableMethods = ['GET', 'POST', 'DELETE', 'PATCH', 'PUT'];
	var loadedLength = 0;
	var trackId : Int = 0;

	var responseHeaders2 : Array<Array<String>>;

	public var onResponse : Int -> String -> Array<Array<String>> -> Void;

	// Passive connection quality monitoring via global JS objects read by Flow's checking_network.flow.
	// Zero overhead when disabled: all methods check window.__flowPendingRequests existence first.
	// Flow enables tracking by initializing globals via hostCall("eval", ...) when monitoring starts.
	//
	// __flowPendingRequests: {id: {startTime, firstByteTime, url}} — timing and debug label.
	//   Entries are deleted on completion/error/timeout.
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

	private function trackStart(url : String) : Void {
		untyped __js__("
			var p = window.__flowPendingRequests;
			if (p) {
				var id = ++window.__flowPendingRequestId;
				var label = {0}.split(/[?#]/, 1)[0];
				// Omit possible userinfo and non-HTTP schemes (e.g. inline data).
				if (label.indexOf('@') >= 0 || (/^[^/]*:/.test(label) && !/^https?:[/][/]/i.test(label))) label = '';
				p[id] = {startTime: performance.now(), firstByteTime: 0, url: label};
				{1} = id;
			}
		", url, trackId);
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

	public function requestExt(post : Bool, responseEncoding : String, encodedParameters : String = "") {
		var me = this;
		#if (haxe_ver >= "4.0.0")
			me.responseAsString = null;
		#else
			me.responseData = null;
		#end
		var r = me.req = js.Browser.createXMLHttpRequest();
		me.trackStart(url);

		if (!Platform.isIE) r.responseType = responseEncoding == "byte" ? ARRAYBUFFER : NONE;

		var encodedResponse = "";

		var onprogress = function(event) {
			if (me.req != r) return;
			me.loadedLength = event.loaded;
			me.trackProgress();
		}

		var onreadystatechange = function(v) {
			if (me.req != r || r.readyState != 4)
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
			me.trackEnd(false);
			me.req = null;
			if (s != null) me.onStatus(s);

			if (responseEncoding == "byte") {
				try {
					encodedResponse = this.respone2bytesString(
						new Uint8Array(r.response),
						r.response.byteLength
					);
				} catch (e : Dynamic) {
					encodedResponse = null;
					Native.println("ERROR: parseBinary reported: " + e);
				}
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
		if (uri == null && encodedParameters != "") uri = encodedParameters;
		if (uri == null) for( p in params ) {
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
				r.open("GET", HttpSupport.appendQuery(url, uri), async);
				uri = null;
			} else
				r.open("GET",url,async);
			if (responseEncoding == "utf8") r.overrideMimeType("text/plain;charset=UTF-8");
		} catch( e : Dynamic ) {
			me.trackEnd(true);
			me.req = null;
			me.onResponse(0, Std.string(e), []);
			return;
		}

		if (Platform.isIE) {
			try {
				r.responseType = responseEncoding == "byte" ? ARRAYBUFFER : NONE;
			} catch (e : Dynamic) {
				untyped console.log(e);
			}
		}

		// Browsers disallow setting withCredentials on a synchronous window request.
		if (async) FlowXhr.applyCredentials(r);

		#if (haxe_ver >= "4.0.0")
			if( !Lambda.exists(headers, function(h) return h.name.toLowerCase() == "content-type") && method != 'GET')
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
			if( !Lambda.exists(headers, function(h) return h.header.toLowerCase() == "content-type") && method != 'GET')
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
			var r = this.req;
			this.trackEnd(true);
			this.req = null;
			r.abort();
		}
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
