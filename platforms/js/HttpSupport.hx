#if js
#if (flow_nodejs || nwjs)
import js.node.Http;
import js.node.Https;
import js.node.http.IncomingMessage;
import js.node.http.ClientRequest;
import js.node.url.URL;
import js.node.Buffer;
import js.node.StringDecoder;

import js.node.Url;

import js.node.Fs;
#else
import js.html.XMLHttpRequest;
import HttpCustom;
#end
#if !flow_nodejs
import js.Browser;
#end
import JSBinflowBuffer;
import js.html.Uint8Array;
#end

class HttpSupport {
	static var TimeoutInterval = 1200000;	// twenty minutes in ms

	static var defaultResponseEncoding = null;

	#if js
	private static function hasHeader(headers : Array<Array<String>>, lowerName : String) : Bool {
		return Lambda.exists(headers, function(h) return h[0].toLowerCase() == lowerName);
	}

	private static function encodeParameters(params : Array<Array<String>>) : String {
		return [for (p in params) StringTools.urlEncode(p[0]) + "=" + StringTools.urlEncode(p[1])].join("&");
	}

	public static function appendQuery(url : String, query : String) : String {
		if (query == "") return url;
		var hash = url.indexOf("#");
		var path = hash < 0 ? url : url.substring(0, hash);
		return path + (path.indexOf("?") < 0 ? "?" : "&") + query + (hash < 0 ? "" : url.substr(hash));
	}
	#end

	#if (js && !flow_nodejs)
	private static var XMLHttpRequestOverriden : Bool = false;
	private static var CORSCredentialsEnabled = true;
	private static function overrideXMLHttpRequest() {
		XMLHttpRequestOverriden = true;

		untyped __js__("
			XMLHttpRequest.prototype.realSend = XMLHttpRequest.prototype.send;
			var newSend = function(vData) { this.withCredentials = HttpSupport.CORSCredentialsEnabled; this.realSend(vData); };
			XMLHttpRequest.prototype.send = newSend;
		");
	}


	private static function isBinflow(url : String) : Bool {
		var binflow_pos  = url.indexOf(".binflow");
		var q_pos = url.indexOf("?");
		return  binflow_pos > 0 && (q_pos > 0 ? binflow_pos < q_pos : true);
	}

	private static function doBinflowHttpRequest(url : String, onDataFn : String -> Void, onErrorFn : String -> Void, onProgressFn : Float -> Float -> Void, onStatusFn : Int -> Void, ?headers : Array<Array<String>>) : Void {
		var finished = false;
		function setupError(e : Dynamic) {
			if (finished) throw e;
			finished = true;
			if (onStatusFn != null) onStatusFn(0);
			onErrorFn(Std.string(e));
		}
		var xhr : js.html.XMLHttpRequest;
		try {
			xhr = new js.html.XMLHttpRequest();
			xhr.open("GET", url, true);
			if (headers != null) for (h in headers) xhr.setRequestHeader(h[0], h[1]);
			xhr.responseType = ARRAYBUFFER;
		} catch (e : Dynamic) {
			setupError(e);
			return;
		}
		xhr.onload = function (oEvent) {
			if (finished) return;
			finished = true;
			if (onStatusFn != null) onStatusFn(xhr.status);
			if (xhr.status != 200)  { onErrorFn("HTTP error : " + xhr.status); return; }
			var arr = new Uint8Array(xhr.response);
			if (xhr.response.byteLength >= 2) {// BOM should present
				onDataFn(untyped new JSBinflowBuffer(xhr.response, 2, cast (xhr.response.byteLength - 2), arr[0] == 0xFF));
			} else {
				onDataFn(untyped new JSBinflowBuffer(xhr.response, 0, 0, true));
			}
		};
		xhr.addEventListener("error", function(e : Dynamic) {
			if (finished) return;
			finished = true;
			onErrorFn("IO error");
		}, false);
		if (onProgressFn != null) xhr.addEventListener("progress", function(e : Dynamic) { if (e.lengthComputable) onProgressFn(e.loaded, e.total); }, false);
		try xhr.send(null) catch (e : Dynamic) setupError(e);
	}

	private static function doBinaryHttpRequest(url : String, onDataFn : String -> Void, onErrorFn : String -> Void, onProgressFn : Float -> Float -> Void, onStatusFn : Int -> Void) : Void {
		var xhr = untyped __js__ ('new XMLHttpRequest();');
		xhr.open("GET", url, true);
		xhr.responseType = "arraybuffer";
		xhr.onload = function (oEvent) {
			if (onStatusFn != null) onStatusFn(xhr.status);
			if (xhr.status != 200)  { onErrorFn("HTTP error : " + xhr.status); return; }
			var arr = new Uint8Array(xhr.response);
			onDataFn(untyped arr);
		};
		xhr.addEventListener("error", function(e : Dynamic) { onErrorFn("IO error"); }, false);
		if (onProgressFn != null) xhr.addEventListener("progress", function(e : Dynamic) { if (e.lengthComputable) onProgressFn(e.loaded, e.total); }, false);
		xhr.send(null);
	}

	public static function enableCORSCredentials(enabled : Bool) : Void {
		CORSCredentialsEnabled = enabled;
	}
	#end

	public static function printHttpRequestDetails(url : String, params : Array<Array<String>>) : Void {
		Native.println("======= HTTP request details:");
		Native.println("URL: " + url);
		Native.println("Parameters: ");
		for (param in params) {
			Native.println(param[0] + ": "+ param[1]);
		}
		Native.println("=======");
	}

	#if (js && (flow_nodejs || nwjs))
	private static function frameDeleteBody(options : HttpsRequestOptions, headers : Array<Array<String>>, body : String) : Void {
		if (options.method == "DELETE" && body != "" && !hasHeader(headers, "content-length") && !hasHeader(headers, "transfer-encoding")) {
			options.headers["Content-Length"] = Std.string(js.node.Buffer.byteLength(body, "utf8"));
		}
	}

	private static function parseUrlToNodeOptions(url : String, ?request : Dynamic = null) : HttpsRequestOptions {
		var options = Url.parse(url);

		var port = options.port == null ? null : Std.parseInt(options.port);
		var protocol = options.protocol;
		var hostname = options.hostname;
		if (port == null) {
			port = protocol == "https:" ? 443 : 80;
		}

		if (protocol == null && request != null) {
			protocol = request.protocol + ":";
		}

		if (hostname == null && request != null) {
			hostname = request.hostname;
		}

		return {
			protocol: protocol,
			host: hostname + ":" + port,
			hostname: hostname,
			port: port,
			path: options.path,
			auth: options.auth
		};
	}

	private static function ignoreRedirectError(error : js.lib.Error) {}

	// Follow the redirects supported by each native using a single cancellable request chain.
	private static function sendNodeRequest(options : HttpsRequestOptions, body : String, follow302 : Bool,
		onResponse : IncomingMessage -> Float -> Void, onError : String -> Void) : Void -> Void {
		var limit = 0.0;
		var setting = js.Node.process.env["FLOW_HTTP_MAX_RESPONSE_BYTES"];
		if (setting != null && setting != "") {
			limit = Std.parseFloat(setting);
			if (~/[^0-9]/.match(setting) || !Math.isFinite(limit) || limit > 9007199254740991.0) {
				onError("Invalid FLOW_HTTP_MAX_RESPONSE_BYTES");
				return function() {};
			}
		}
		var active : ClientRequest = null;
		var hops = 0;
		function send(current : HttpsRequestOptions) {
			var req : ClientRequest = null;
			var received = false;
			function requestError(error : js.lib.Error) {
				if (active == req && !received) {
					active = null;
					onError(error.message);
				}
			}
			function receive(response : IncomingMessage) {
				if (active != req) {
					response.destroy();
					return;
				}
				var location : String = untyped response.headers.location;
				if (location == null || (response.statusCode != 301 && !(follow302 && response.statusCode == 302))) {
					received = true;
					onResponse(response, limit);
					return;
				}

				active = null;
				// A discarded hop can still emit errors. Don't let its listener retain
				// the active request and its response body through the shared chain.
				req.removeListener('error', requestError);
				req.on('error', ignoreRedirectError);
				// Let Node release an empty response back to its agent. Never wait for
				// an intermediate body of unknown or nonzero length.
				if (response.headers["content-length"] == "0" && response.headers["transfer-encoding"] == null)
					response.resume();
				else
					response.destroy();
				if (++hops > 10) {
					onError("Too many HTTP redirects");
					return;
				}
				var hostname = current.hostname == null ? "localhost" : current.hostname;
				if (hostname.indexOf(":") >= 0) hostname = "[" + hostname + "]";
				var protocol = current.protocol == null ? "http:" : current.protocol;
				var path = current.path == null ? "" : current.path;
				if (!StringTools.startsWith(path, "/")) path = "/" + path;
				// The base contains no userinfo. Only a destination's own URL supplies auth.
				var address = protocol + "//" + hostname + ":" + current.port + path;
				var base = try new URL(address) catch (e : Dynamic) null;
				var target = try base == null ? null : new URL(location, base) catch (e : Dynamic) null;
				if (target == null || (target.protocol != "http:" && target.protocol != "https:") ||
					(protocol == "https:" && target.protocol != "https:")) {
					onError("Unsupported HTTP redirect destination");
					return;
				}
				var next = try parseUrlToNodeOptions(target.href) catch (e : Dynamic) null;
				if (next == null) {
					onError("Invalid HTTP redirect destination");
					return;
				}
				var sameOrigin = base.origin == target.origin;
				if (!sameOrigin && ((current.method != "GET" && current.method != "HEAD") || body != "")) {
					onError("Cannot redirect this request to a different origin");
					return;
				}
				next.method = current.method;
				next.headers = sameOrigin ? current.headers : {};
				send(next);
			}
			try {
				req = current.protocol == "https:" ? Https.request(current, receive) : Http.request(current, receive);
				active = req;
				req.on('error', requestError);
				if (body != "") req.write(body);
				req.end();
			} catch (e : Dynamic) {
				active = null;
				if (req != null) req.abort();
				onError("Could not send HTTP request");
			}
		}
		send(options);
		return function() {
			var req = active;
			active = null;
			if (req != null) req.abort();
		};
	}
	#end

	public static function httpRequest(url : String, post : Bool, headers : Array<Array<String>>,
		params : Array<Array<String>>, onDataFn : String -> Void, onErrorFn : String -> Void,
		onStatusFn : Int -> Void, ?request : Dynamic = null) : Void {
		#if !flow_nodejs
		function notifyError(err : String) {
			try {
				onErrorFn(err);
			} catch (e : Dynamic) {
				Native.println("FATAL ERROR: http.onError reported: " + e);
				HttpSupport.printHttpRequestDetails(url, params);
				Assert.printExnStack("Trace: :");
				Native.callFlowCrashHandlers("[HTTP onError]: " + e);
			}
		}
		#end
		#if js
		var query = try encodeParameters(params) catch (e : js.lib.Error.URIError) {
			#if (flow_nodejs || nwjs)
			onErrorFn(Std.string(e));
			#else
			notifyError(Std.string(e));
			#end
			return;
		};
		#end
		#if flow_nodejs

		var options : HttpsRequestOptions = parseUrlToNodeOptions(url, request);

		options.method = post ? "POST" : "GET";
		options.headers = {};

		for (pair in headers) {
			options.headers[pair[0]] = pair[1];
		}

		if (!hasHeader(headers, "content-type")) {
			options.headers["Content-Type"] = "application/x-www-form-urlencoded";
		}

		if (!post) options.path = appendQuery(options.path, query);

		var responseHandler = function(response : IncomingMessage, limit : Float) {
			onStatusFn(response.statusCode);

			readNodeText(response, options.method, limit, null, function(rawData) {
				if (response.statusCode >= 200 && response.statusCode < 400)
					onDataFn(rawData);
				else
					onErrorFn(rawData);
			}, onErrorFn);
		};
		sendNodeRequest(options, post ? query : "", false, responseHandler, function(error) {
			onStatusFn(0);
			onErrorFn(error);
		});
		#else
		#if js
		if (!XMLHttpRequestOverriden) overrideXMLHttpRequest();

		if (!post && isBinflow(url) && Util.getParameter("arraybuffer") != "0") {
			doBinflowHttpRequest(appendQuery(url, query), onDataFn, onErrorFn, null, onStatusFn, headers);
			return;
		}
		#end

		var handled = false;	// Whether the request has already completed, failed or timed out

#if js
		var http = new haxe.Http(url);
		if (!post) http.url = appendQuery(url, query);
		#if nwjs
		var nodeRequest : js.node.http.ClientRequest = null;
		#end
		// Set up timeout
		var checkTimeout = function() {
			if (!handled) {
				handled = true;
				onErrorFn(url + ": request timed out");
				#if nwjs
				if (nodeRequest != null) nodeRequest.abort();
				#else
				http.cancel();
				#end
			}
		}
		var timeoutInspector = haxe.Timer.delay(checkTimeout, TimeoutInterval);
		var stopTimer = function () {
			timeoutInspector.stop();
		}
#else
		var http = new haxe.Http(url);
		http.cnxTimeout = TimeoutInterval / 1000.0 // ms to seconds;
		var stopTimer = function () {}
#end

		http.onData = function (res: String) {
			if (!handled) {
				handled = true;
				stopTimer();
				try {
					onDataFn(res);
				} catch (e : Dynamic) {
					Native.println("FATAL ERROR: http.onData reported: " + e);
					HttpSupport.printHttpRequestDetails(url, params);
					Assert.printExnStack("Trace: :");
					Native.callFlowCrashHandlers("[HTTP onData]: " + e);
				}
			} else {
				// Ignore result as the request most probably timed out and onError was called already
			}
		}

		http.onError = function (err: String) {
			if (!handled) {
				handled = true;
				stopTimer();
				notifyError(err);
			} else {
				// Ignore error as the request most probably timed out and onError was called already
			}
		}

		http.onStatus = function(status: Int) {
			if (!handled) {
				try {
					onStatusFn(status);
				} catch (e : Dynamic) {
					Native.println("FATAL ERROR: http.onStatus reported: " + e);
					HttpSupport.printHttpRequestDetails(url, params);
					Assert.printExnStack("Trace: :");
					Native.callFlowCrashHandlers("[HTTP onStatus]: " + e);
				}

				if (status < 200 || status >= 400) {
					// There was probably an error with the request
					Errors.report("Http request to " + url + " returned status: " + status);
				}
			} else {
				// Nothing to do, we have handled the request already
			}
		}

		#if js
		if (post && query != "") {
			#if !nwjs
			http.setPostData(query);
			#end
			if (!hasHeader(headers, "content-type"))
				headers = headers.concat([["Content-Type", "application/x-www-form-urlencoded"]]);
		}
		#else
		for (param in params) {
			http.setParameter(param[0], param[1]);
		}
		#end

		// and headers
		#if !nwjs
		for (header in headers) {
			http.setHeader(header[0], header[1]);
		}
		#end

		#if (js && !nwjs)
		http.async = true;
		#end

		#if nwjs
		function receive(response : IncomingMessage) {
			http.onStatus(response.statusCode);
			var chunks = [];
			response.setEncoding('utf8');
			response.on('error', function(e) http.onError(Std.string(e)));
			response.on('data', function(chunk : String) chunks.push(chunk));
			response.on('end', function(_) {
				if (response.statusCode >= 200 && response.statusCode < 400) http.onData(chunks.join(""));
				else http.onError("Http Error #" + response.statusCode);
			});
		}
		try {
			// HttpNodeJs drops the query. Escape only raw Unicode in the parsed path
			// and query, preserving existing escapes and literal dot segments.
			var options = parseUrlToNodeOptions(http.url, request);
			options.path = ~/[^\x00-\x7f]+/g.map(options.path, function(r) return StringTools.urlEncode(r.matched(0)));
			options.method = post ? "POST" : "GET";
			options.headers = {};
			for (h in headers) options.headers[h[0]] = h[1];
			nodeRequest = options.protocol == "https:" ? Https.request(options, receive) : Http.request(options, receive);
			nodeRequest.on('error', function(e) http.onError(e.message));
			if (post && query != "") nodeRequest.write(query);
			nodeRequest.end();
		} catch (e : Dynamic) {
			if (handled) throw e;
			if (nodeRequest != null) nodeRequest.destroy();
			http.onError(Std.string(e));
		}
		#elseif js
		try http.request(post) catch (e : Dynamic) {
			// HttpJs handles open failures, but header setup and send can throw.
			if (handled) throw e;
			@:privateAccess http.req = null;
			http.onError(Std.string(e));
		}
		#else
		http.request(post);
		#end
		#end
	}

	public static function httpCustomRequestNative(url : String, method : String, headers : Array<Array<String>>,
		params: Array<Array<String>>, data : String, responseEncoding : String, onResponseFn : Int -> String -> Array<Array<String>> -> Void, async : Bool, ?request : Dynamic = null) : Void {

		if (defaultResponseEncoding != null && responseEncoding == "auto") {
			responseEncoding = defaultResponseEncoding;
		}

		if ((method == 'DELETE' || method == 'PATCH' || method == "PUT") && !hasHeader(headers, "if-match")) {
			headers = headers.concat([["If-Match", "*"]]);
		}

		#if js
		#if (flow_nodejs || nwjs)
		var respond = onResponseFn;
		#else
		function respond(status : Int, body : String, fields : Array<Array<String>>) {
			try onResponseFn(status, body, fields) catch (e : Dynamic) {
				Native.println("FATAL ERROR: http.onResponse reported: " + e);
				HttpSupport.printHttpRequestDetails(url, params);
				Assert.printExnStack("Trace: :");
				Native.callFlowCrashHandlers("[HTTP onResponse]: " + e);
			}
		}
		#end
		// Reject malformed UTF-16 before starting a timer or opening a transport.
		var query = try data == "" ? encodeParameters(params) : "" catch (e : js.lib.Error.URIError) {
			respond(0, Std.string(e), []);
			return;
		};
		#end

		#if (flow_nodejs || nwjs)

		if (StringTools.startsWith(url, "file://") && method == "GET") {
			Fs.readFile(url.substring(7, url.length), function(err, data) {
				var status = err != null ? 0 : 200;
				var data = err != null ? err.message : data.toString();
				onResponseFn(status, data, []);
			});
			return;
		}

		var options : HttpsRequestOptions = parseUrlToNodeOptions(url, request);

		options.method = method;
		options.headers = {};

		for (pair in headers) {
			options.headers[pair[0]] = pair[1];
		}

		if (!hasHeader(headers, "content-type")) {
			options.headers["Content-Type"] = "application/x-www-form-urlencoded";
		}

		if (data == "") {
			if (method == "GET") options.path = appendQuery(options.path, query);
			else data = query;
		}
		frameDeleteBody(options, headers, data);

		var responseHandler = function(response : IncomingMessage, limit : Float) {
			var responseHeaders : Array<Array<String>> = new Array();
			for (key in response.headers.keys()) {
				responseHeaders.push([key, response.headers[key]]);
			}

			readNodeText(response, method, limit, null,
				function(text) onResponseFn(response.statusCode, text, responseHeaders),
				function(error) onResponseFn(0, error, responseHeaders));
		};

		sendNodeRequest(options, data, false, responseHandler, function(error) onResponseFn(0, error, []));
		#else
		var handled = false;	// Whether the request has already completed, failed or timed out

		#if (js && !nwjs)
		var http = new HttpCustom(url, method);
		#else
		var http = new HttpCustom(url);
		#end

		// Set up timeout
		var checkTimeout = function() {
			if (!handled) {
				handled = true;
				http.cancel();
				onResponseFn(408, url + ": request timed out", []);
			}
		}
		if (data != "") {
			http.setPostData(data);
		}

		#if js

		if (!XMLHttpRequestOverriden) overrideXMLHttpRequest();

		if (method == "GET" && data == "" && async && isBinflow(url) && Util.getParameter("arraybuffer") != "0") {
			var responseStatus = 0;
			var onStatusFn = function (status) {
				responseStatus = status;
			}

			var onDataFn = function (data) {
				onResponseFn(responseStatus, data, []);
			}

			doBinflowHttpRequest(appendQuery(url, query), onDataFn, onDataFn, null, onStatusFn, headers);
			return;
		}
		#end
		var timeoutInspector = haxe.Timer.delay(checkTimeout, TimeoutInterval);

		#if (js && !nwjs)
		http.onResponse = function (status: Int, data: String, headers: Array<Array<String>>) {
			if (!handled) {
				handled = true;

				timeoutInspector.stop();
				respond(status, data, headers);

				if (status < 200 || status >= 400) {
					// There was probably an error with the request
					Errors.report("Http request to " + url + " returned status: " + status);
				}
			} else {
				// Ignore error as the request most probably timed out and onError was called already
			}
		}
		#else
		var status = 0;

		http.onData = function (res: String) {
			if (!handled) {
				handled = true;
				timeoutInspector.stop();
				try {
					onResponseFn(status, res, []);
				} catch (e : Dynamic) {
					Native.println("FATAL ERROR: http.onData reported: " + e);
					HttpSupport.printHttpRequestDetails(url, params);
					Assert.printExnStack("Trace: :");
					Native.callFlowCrashHandlers("[HTTP onData]: " + e);
				}
			} else {
				// Ignore result as the request most probably timed out and onError was called already
			}
		}

		http.onError = function (err: String) {
			if (!handled) {
				handled = true;
				timeoutInspector.stop();
				try {
					onResponseFn(status, err, []);
				} catch (e : Dynamic) {
					Native.println("FATAL ERROR: http.onError reported: " + e);
					HttpSupport.printHttpRequestDetails(url, params);
					Assert.printExnStack("Trace: :");
					Native.callFlowCrashHandlers("[HTTP onError]: " + e);
				}
			} else {
				// Ignore error as the request most probably timed out and onError was called already
			}
		}

		http.onStatus = function(_status: Int) {
			if (!handled) {
				status = _status;

				if (status < 200 || status >= 400) {
					// There was probably an error with the request
					Errors.report("Http request to " + url + " returned status: " + status);
				}
			} else {
				// Nothing to do, we have handled the request already
			}
		}
		#end

		#if !js
		for (param in params) {
			http.setParameter(param[0], param[1]);
		}
		#end

		// and headers
		for (header in headers) {
			http.setHeader(header[0], header[1]);
		}

		#if (js && !nwjs)
		http.async = async;
		try http.requestExt(method == "POST", responseEncoding, query) catch (e : Dynamic) {
			// Release monitoring and ignore late XHR events before reporting setup/send failures.
			if (handled) throw e;
			http.cancel();
			http.onResponse(0, Std.string(e), []);
		}
		#else
		http.request(method == "POST");
		#end
		#end
	}

	// Full implementation of streaming HTTP requests that handles Server-Sent Events (SSE)
	// and other streaming response formats
	public static function httpStreamingRequestNative(
		url : String, method : String, headers : Array<Array<String>>,
		params: Array<Array<String>>, data : String, responseEncoding : String,
		onChunkFn : String -> Float -> Float -> Array<Array<String>> -> Void,
		onCompleteFn : Int -> String -> Array<Array<String>> -> Void,
		onErrorFn : String -> Void,
		async : Bool,
		timeout : Int) : Void -> Void {

		if (defaultResponseEncoding != null && responseEncoding == "auto") {
			responseEncoding = defaultResponseEncoding;
		}

		#if js
		var query = try data == "" ? encodeParameters(params) : "" catch (e : js.lib.Error.URIError) {
			onErrorFn(Std.string(e));
			return function() {};
		};
		#end

		#if (js && !flow_nodejs)
		// Browser JavaScript implementation
		if (!XMLHttpRequestOverriden) overrideXMLHttpRequest();

		// Add required headers for streaming
		var hasAcceptHeader = false;
		for (header in headers) {
			if (header[0].toLowerCase() == "accept") {
				hasAcceptHeader = true;
				break;
			}
		}

		// Add accept header for SSE if not present
		if (!hasAcceptHeader) {
			headers.push(["Accept", "text/event-stream"]);
		}

		var accumulatedResponse = "";
		var isCompleted = false;
		var xhr = js.Browser.createXMLHttpRequest();
		var responseHeaders : Array<Array<String>> = [];

		// Setup abort function
		var cancelFn = function() {
			if (!isCompleted) {
				xhr.abort();
			}
		};

		// Create reusable timeout handling functions
		var timeoutId = null;

		// Function to handle timeout expiration
		var handleTimeout = function() {
			if (!isCompleted) {
				isCompleted = true;
				xhr.abort();
				onErrorFn("Request timed out after " + timeout + "ms");
			}
		};

		// Function to clear the timeout
		var clearTimeout = function() {
			if (timeoutId != null) {
				timeoutId.stop();
				timeoutId = null;
			}
		};

		// Function to set up the timeout
		var setupTimeout = function() {
			if (timeout > 0 && !isCompleted) {
				timeoutId = haxe.Timer.delay(handleTimeout, timeout);
			}
		};

		// Function to reset the timeout
		var resetTimeout = function() {
			clearTimeout();
			setupTimeout();
		};

		// Initial timeout setup
		setupTimeout();

		// Prepare URL with query parameters for GET requests
		var finalUrl = method == "GET" ? appendQuery(url, query) : url;

		// Setup request
		xhr.open(method, finalUrl, async);

		// Add headers
		for (header in headers) {
			xhr.setRequestHeader(header[0], header[1]);
		}

		// Previous response length to track new content
		var prevResponseLength = 0;

		// Setup event handlers for streaming response
		untyped xhr.onreadystatechange = function() {
			// readyState 3 = LOADING (data is being received)
			// readyState 4 = DONE (request complete)
			if (xhr.readyState >= 2 && !isCompleted) {
				try {
					// Extract response headers once available (readyState >= 2)
					if (xhr.readyState >= 2 && responseHeaders.length == 0) {
						var headerStr = xhr.getAllResponseHeaders();
						if (headerStr != null) {
							var headerLines = headerStr.split("\r\n");
							// Safe iteration through headerLines (it's an Array<String>, so iteration is safe)
							for (i in 0...headerLines.length) {
								var line = headerLines[i];
								if (line != null && line != "") {
									var parts = line.split(":");
									if (parts.length >= 2) {
										var headerName = StringTools.trim(parts[0]);
										// Instead of using parts.slice, manually extract the value portion
										var valueIndex = line.indexOf(":");
										var headerValue = "";
										if (valueIndex >= 0 && valueIndex + 1 < line.length) {
											headerValue = StringTools.trim(line.substr(valueIndex + 1));
										}

										if (headerName != "") {
											responseHeaders.push([headerName, headerValue]);
										}
									}
								}
							}
						}
					}

					// Process data when available (readyState >= 3)
					if (xhr.readyState >= 3) {
						// Get only the new data from responseText
						var newData = "";
						// Only process if we have new data to handle
						if (xhr.responseText.length > prevResponseLength) {
							// Reset the timeout timer since we received new data
							resetTimeout();

							newData = xhr.responseText.substring(prevResponseLength);
							prevResponseLength = xhr.responseText.length;
							accumulatedResponse = xhr.responseText;

							// Call the chunk handler with new data and response headers
							onChunkFn(newData, prevResponseLength,
								xhr.getResponseHeader("Content-Length") != null ?
								Std.parseFloat(xhr.getResponseHeader("Content-Length")) : 0,
								responseHeaders);
						}
					}

					// If complete, call completion handler
					if (xhr.readyState == 4) {
						// Clear timeout on completion
						clearTimeout();

						isCompleted = true;
						onCompleteFn(xhr.status, accumulatedResponse, responseHeaders);
					}
				} catch (e : Dynamic) {
					if (!isCompleted) {
						isCompleted = true;
						// Clear timeout
						clearTimeout();
						onErrorFn("Error processing response: " + Std.string(e));
					}
				}
			}
		};

		// Handle errors
		untyped xhr.onerror = function() {
			if (!isCompleted) {
				isCompleted = true;
				if (timeoutId != null) {
					timeoutId.stop(); // Changed from haxe.Timer.clear(timeoutId)
				}
				onErrorFn("Network error occurred");
			}
		};

		// Send the request with data if applicable
		if (method == "POST" || method == "PUT" || method == "PATCH" || method == "DELETE") {
			if (data != "") {
				xhr.send(data);
			} else if (params.length > 0) {
				if (!hasHeader(headers, "content-type")) xhr.setRequestHeader("Content-Type", "application/x-www-form-urlencoded");
				xhr.send(query);
			} else {
				xhr.send();
			}
		} else {
			xhr.send();
		}

		return cancelFn;

		#elseif (js && flow_nodejs)
		// Node.js implementation
		var options : HttpsRequestOptions = parseUrlToNodeOptions(url);
		var isCompleted = false;
		var cancelRequest : Void -> Void = null;

		// Create reusable timeout handling functions
		var timeoutId = null;

		// Function to handle timeout expiration
		var handleTimeout = function() {
			if (!isCompleted && cancelRequest != null) {
				isCompleted = true;
				cancelRequest();
				onErrorFn("Request timed out after " + timeout + "ms");
			}
		};

		// Function to clear the timeout
		var clearTimeout = function() {
			if (timeoutId != null) {
				timeoutId.stop();
				timeoutId = null;
			}
		};

		// Function to set up the timeout
		var setupTimeout = function() {
			if (timeout > 0 && !isCompleted) {
				timeoutId = haxe.Timer.delay(handleTimeout, timeout);
			}
		};

		// Function to reset the timeout
		var resetTimeout = function() {
			clearTimeout();
			setupTimeout();
		};

		// Initial timeout setup
		setupTimeout();

		// Configure the request options
		options.method = method;
		options.headers = {};

		// Set headers
		for (header in headers) {
			options.headers[header[0]] = header[1];
		}

		// Set default content type if not provided
		if (!hasHeader(headers, "content-type") && (method == "POST" || method == "PUT" || method == "PATCH" ||
			(method == "DELETE" && data == "" && params.length > 0))) {
			options.headers["Content-Type"] = "application/x-www-form-urlencoded";
		}

		// Prepare the payload
		var payload = data;
		if (data == "" && params.length > 0) {
			if (method == "GET") options.path = appendQuery(options.path, query);
			else payload = query;
		}
		frameDeleteBody(options, headers, payload);

		// Handle the response
		var responseHandler = function(response : IncomingMessage, limit : Float) {
			// Extract headers
			var responseHeaders : Array<Array<String>> = [];
			var headersObj = response.headers;
			var headerNames = Reflect.fields(headersObj);
			for (key in headerNames) {
				var value = Reflect.field(headersObj, key);
				if (value != null) {
					responseHeaders.push([key, value]);
				}
			}

			// Process data chunks as they arrive
			readNodeText(response, method, limit, function(chunk, loaded) {
				if (!isCompleted) {
					// Reset the timeout timer since we received data
					resetTimeout();

					// Call chunk handler with new data and response headers
					onChunkFn(chunk, loaded,
						(Reflect.hasField(headersObj, "content-length") && Reflect.field(headersObj, "content-length") != null) ?
						Std.parseFloat(Reflect.field(headersObj, "content-length")) : 0,
						responseHeaders);
				}
			}, function(responseData) {
				if (!isCompleted) {
					isCompleted = true;
					// Clear timeout on completion
					clearTimeout();
					onCompleteFn(response.statusCode, responseData, responseHeaders);
				}
			}, function(err) {
				if (!isCompleted) {
					isCompleted = true;
					// Clear timeout on error
					clearTimeout();
					onErrorFn(Std.string(err));
				}
			});
		};

		cancelRequest = sendNodeRequest(options, payload, true, responseHandler, function(err) {
			if (!isCompleted) {
				isCompleted = true;
				clearTimeout();
				onErrorFn(err);
			}
		});

		// Return cancellation function
		return function() {
			if (!isCompleted) {
				isCompleted = true;
				clearTimeout();
				cancelRequest();
			}
		};

		#else
		// Fallback for other platforms - simulate streaming with the standard request
		var fullResponse = "";

		httpCustomRequestNative(
			url, method, headers, params, data, responseEncoding,
			function(status, response, responseHeaders) {
				if (response.length > 0) {
					onChunkFn(response, response.length, response.length, responseHeaders);
				}
				fullResponse = response;
				onCompleteFn(status, response, responseHeaders);
			},
			async
		);

		// Return no-op cancel function
		return function() {};
		#end
	}

	public static function preloadMediaUrl(url : String, onSuccessFn : Void -> Void, onErrorFn : String -> Void) : Void {
		// STUB; native only used in the C++ target
	}

	#if (js && (flow_nodejs || nwjs))
	private static function readNodeText(response : IncomingMessage, method : String, limit : Float,
		onChunk : String -> Int -> Void, onComplete : String -> Void, onError : String -> Void) : Void {
		final tooLarge = "HTTP response exceeds the configured byte limit";
		var finished = false;
		var text = "";
		var received = 0.0;
		function fail(message : String) {
			if (finished) return;
			finished = true;
			text = "";
			response.destroy();
			onError(message);
		}
		response.on('error', function(error) fail(Std.string(error)));

		// On HEAD and 304, Content-Length can describe a representation we won't receive.
		if (limit > 0) {
			var length : String = response.headers["content-length"];
			var status = response.statusCode;
			var verb = method.toUpperCase();
			var allowsBody = verb != "HEAD" && status >= 200 && status != 204 && status != 205 &&
				status != 304 && !(verb == "CONNECT" && status < 300);
			if (allowsBody && length != null && response.headers["transfer-encoding"] == null &&
				~/^[0-9]+$/.match(length) && Std.parseFloat(length) > limit) {
				fail(tooLarge);
				return;
			}
		}

		var decoder = new StringDecoder("utf8");
		function decode(bytes : Null<Buffer>) {
			var chunk : String;
			try {
				chunk = bytes == null ? decoder.end() : decoder.write(bytes);
				if (chunk == "") return;
				text += chunk;
			} catch (e : Dynamic) {
				fail("Could not decode or store HTTP response text");
				return;
			}
			if (onChunk != null) onChunk(chunk, text.length);
		}
		response.on('data', function(bytes : Buffer) {
			if (finished) return;
			received += bytes.length;
			if (limit > 0 && received > limit) fail(tooLarge);
			else decode(bytes);
		}).on('end', function(_) {
			if (finished) return;
			decode(null);
			if (!finished) {
				finished = true;
				onComplete(text);
			}
		});
	}
	#end

	public static function downloadFile(url : String, onDataFn : String -> Void, onErrorFn : String -> Void, onProgressFn : Float -> Float -> Void) : Void {
		#if flash
		var loader = new flash.net.URLLoader();
		loader.addEventListener(flash.events.Event.COMPLETE, function(e : Dynamic) {
			try {
				onDataFn(loader.data);
			} catch (e : Dynamic) {
				Native.println("FATAL ERROR: download file reported: " + e);
				Assert.printExnStack("Trace: :");
				Native.callFlowCrashHandlers("[downloadFile onData]: " + e);
			}
		});
		loader.addEventListener(flash.events.IOErrorEvent.IO_ERROR, function(e : Dynamic) { onErrorFn(e.text); } );
		loader.addEventListener(flash.events.ProgressEvent.PROGRESS, function(e : Dynamic) {
			if (e.bytesTotal > 0)
				onProgressFn(e.bytesLoaded, e.bytesTotal);
			else
				onProgressFn(e.bytesLoaded, Math.max(2*1024*1024, e.bytesLoaded)); // bytesLoaded = 0 for gzipped content for example.
		} );
		loader.load(new flash.net.URLRequest(url));

		#elseif (js && nwjs)
			if (isBinflow(url) && Util.getParameter("arraybuffer") != "0") {
				doBinflowHttpRequest(url, onDataFn, onErrorFn, onProgressFn, null);
			} else {
				doBinaryHttpRequest(url, onDataFn, onErrorFn, onProgressFn, null);
			}
		#elseif (js && flow_nodejs)
		// TO DO: Implement

		#elseif js

		if (isBinflow(url) && Util.getParameter("arraybuffer") != "0") {
			doBinflowHttpRequest(url, onDataFn, onErrorFn, onProgressFn, null);
		} else {
			var loader = new js.html.XMLHttpRequest();
			loader.addEventListener("load", function(e : Dynamic) { if (loader.status == 200) onDataFn(loader.responseText); else onErrorFn("HTTP error : " + loader.status); }, false);
			loader.addEventListener("error", function(e : Dynamic) { onErrorFn("IO error"); }, false);
			loader.addEventListener("progress", function(e : Dynamic) { if (e.lengthComputable) onProgressFn(e.loaded, e.total); }, false);
			loader.open("GET", url, true);
			loader.send("");
		}
		#end
	}

	public static function uploadNativeFile(
			file : Dynamic,
			url : String,
			params: Array<Array<String>>,
			headers: Array<Array<String>>,
			onOpenFn: Void -> Void,
			onDataFn: String -> Void,
			onErrorFn: String -> Void,
			onProgressFn: Float -> Float -> Void,
			onCancelFn: Void -> Void) : Void -> Void {

		var cancelFn = function() {};

		#if flash

		file.addEventListener(flash.events.IOErrorEvent.IO_ERROR, function(e) {
			onErrorFn(e);
		});

		file.addEventListener(flash.events.Event.OPEN, function(e) {
			onOpenFn();
		});

		file.addEventListener(flash.events.DataEvent.UPLOAD_COMPLETE_DATA, function(e: flash.events.DataEvent) {
			onDataFn(e.data);
		});

		file.addEventListener(flash.events.ProgressEvent.PROGRESS, function(e: flash.events.ProgressEvent) {
			onProgressFn(e.bytesLoaded, e.bytesTotal);
		});

		file.addEventListener(flash.events.Event.CANCEL, function(e) {
			onCancelFn();
		});

		var request = new flash.net.URLRequest(url);
		request.method = flash.net.URLRequestMethod.POST;
		var vars = new flash.net.URLVariables();

		var payloadName = "";

		for (param in params) {
			var key = param[0];
			var value = param[1];
			if (key != "uploadDataFieldName") {
				Reflect.setField(vars, key, value);
			} else {
				payloadName = value;
			}
		}

		request.data = vars;

		if (payloadName == "") {
			file.upload(request);
		} else {
			file.upload(request, payloadName);
		}

		#elseif (js && !flow_nodejs)


		var xhr : Dynamic = untyped __js__ ("new XMLHttpRequest()");

		xhr.open("POST", url, true);
		onOpenFn();

		xhr.onload = xhr.onerror = function() {
			if(xhr.status != 200) { onErrorFn(xhr.status + ": " + xhr.responseText); } else { onDataFn(xhr.responseText); }
		};

		xhr.upload.onprogress = function(event) {
			onProgressFn(event.loaded, event.total);
		};

		var form_data : Dynamic = untyped __js__ ("new FormData()");
		form_data.append("Filename", file.name);

		var payloadName = "Filedata";
		for (p in params) {
			if (p[0] != "uploadDataFieldName") {
				form_data.append(p[0], p[1]);
			} else {
				payloadName = p[1];
			}
		};
		form_data.append(payloadName, file, file.name);

		for (header in headers) {
			xhr.setRequestHeader(header[0], header[1]);
		}

		cancelFn = function() {
			xhr.abort();
		}

		xhr.send(form_data);
		#end

		return cancelFn;
	}

	public static function uploadNativeFiles(
			files: Array<Dynamic>,
			url: String,
			params: Array<Array<String>>,
			headers: Array<Array<String>>,
			onOpenFn: Void -> Void,
			onDataFn: String -> Void,
			onErrorFn: String -> Void,
			onProgressFn: Float -> Float -> Void,
			onCancelFn: Void -> Void
		): Void -> Void {

		var cancelFn = function() {};

		#if flash

		var completedFiles = 0;
		var totalFiles = files.length;

		for (file in files) {
			file.addEventListener(flash.events.IOErrorEvent.IO_ERROR, function(e) {
				onErrorFn(e);
			});

			file.addEventListener(flash.events.Event.OPEN, function(e) {
				onOpenFn();
			});

			file.addEventListener(flash.events.DataEvent.UPLOAD_COMPLETE_DATA, function(e: flash.events.DataEvent) {
				completedFiles++;
				if (completedFiles == totalFiles) {
					onDataFn(e.data);
				}
			});

			file.addEventListener(flash.events.ProgressEvent.PROGRESS, function(e: flash.events.ProgressEvent) {
				onProgressFn(e.bytesLoaded, e.bytesTotal);
			});

			file.addEventListener(flash.events.Event.CANCEL, function(e) {
				onCancelFn();
			});

			var request = new flash.net.URLRequest(url);
			request.method = flash.net.URLRequestMethod.POST;
			var vars = new flash.net.URLVariables();

			var payloadName = "";

			for (param in params) {
				var key = param[0];
				var value = param[1];
				if (key != "uploadDataFieldName") {
					Reflect.setField(vars, key, value);
				} else {
					payloadName = value;
				}
			}

			request.data = vars;

			if (payloadName == "") {
				file.upload(request);
			} else {
				file.upload(request, payloadName);
			}
		}

		#elseif (js && !flow_nodejs)

		var xhr: Dynamic = untyped __js__ ("new XMLHttpRequest()");

		xhr.open("POST", url, true);
		onOpenFn();

		xhr.onload = xhr.onerror = function() {
			if (xhr.status != 200) {
				onErrorFn("" + xhr.status);
			} else {
				onDataFn(xhr.responseText);
			}
		};

		xhr.upload.onprogress = function(event) {
			onProgressFn(event.loaded, event.total);
		};

		var form_data: Dynamic = untyped __js__ ("new FormData()");
		
		for (p in params) {
			form_data.append(p[0], p[1]);
		};

		for (file in files) {
			form_data.append(file.name, file, file.name);
		}

		for (header in headers) {
			xhr.setRequestHeader(header[0], header[1]);
		}

		cancelFn = function() {
			xhr.abort();
		}

		xhr.send(form_data);

		#end

		return cancelFn;
	}

	public static function removeUrlFromCache(url: String) : Void {
		// NOP
		Native.println("removeUrlFromCache not implemented");
	}

	public static function clearUrlCache() : Void  {
		// NOP
		Native.println("clearUrlCache not implemented");
	}

	public static function sendHttpRequestWithAttachments(url : String, headers : Array<Array<String>>, params : Array<Array<String>>,
			attachments : Array<Array<String>>, onDataFn : String -> Void, onErrorFn : String -> Void) : Void {
		#if (js && !flow_nodejs)
		#if !nwjs
		if (attachments.length > 0) {
			onErrorFn("A browser cannot upload files by local path; use uploadClientFile or uploadClientFiles with selected files");
			return;
		}
		#end

		var xhr = new js.html.XMLHttpRequest();

		xhr.open("POST", url, true);

		xhr.onload = function() {
			if (xhr.status != 200) {
				onErrorFn("" + xhr.status);
			} else {
				onDataFn(xhr.responseText);
			}
		};

		xhr.onerror = function() {
			onErrorFn("" + xhr.status);
		};

		var form = new js.html.FormData();

		// Adding parameters to the form_data
		for (param in params) {
			form.append(param[0], param[1]);
		}

		// Set headers
		for (header in headers) {
			xhr.setRequestHeader(header[0], header[1]);
		}

		#if nwjs
		if (attachments.length > 0) {
			appendAttachment(xhr, form, attachments, 0, onErrorFn);
			return;
		}
		#end
		xhr.send(form);
		#else
		onErrorFn("Multipart path uploads are not supported on this target");
		#end
	}

	#if (js && nwjs && !flow_nodejs)
	private static function appendAttachment(xhr : js.html.XMLHttpRequest, form : js.html.FormData,
			attachments : Array<Array<String>>, index : Int, onErrorFn : String -> Void) : Void {
		var attachment = attachments[index];
		var path = attachment[1];
		try Fs.readFile(path, function(err, bytes) {
			if (err != null) {
				onErrorFn("Could not read attachment");
				return;
			}
			// Snapshot directly into the named File that FormData needs.
			try {
				form.append(attachment[0], new js.html.File([bytes], js.node.Path.basename(path)));
			} catch (e : Dynamic) {
				onErrorFn("Could not read attachment");
				return;
			}
			if (index + 1 == attachments.length) {
				xhr.send(form);
			} else {
				appendAttachment(xhr, form, attachments, index + 1, onErrorFn);
			}
		}) catch (e : Dynamic) {
			onErrorFn("Could not read attachment");
		}
	}
	#end

	public static function setDefaultResponseEncoding (responseEncoding : String) : Void {
		defaultResponseEncoding = responseEncoding;

		var encodingName = "";
		if (responseEncoding == "auto") {
			encodingName = "auto";
		} else if (responseEncoding == "utf8_js") {
			encodingName = "utf8 with surrogate pairs";
		} else if (responseEncoding == "utf8") {
			encodingName = "utf8 without surrogate pairs";
		} else if (responseEncoding == "byte") {
			encodingName = "raw byte";
		} else {
			encodingName = "auto";
		}

		Native.println("Default response encoding switched to '" + encodingName + "'");
	}
}
