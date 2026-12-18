#if js
#if (flow_nodejs || nwjs)
import js.node.Http;
import js.node.Https;
import js.node.http.IncomingMessage;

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
		for (h in headers) {
			var name = h[0];
			if (name.length == lowerName.length && name.toLowerCase() == lowerName) return true;
		}
		return false;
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

	#if !nwjs
	// Arm only requests still pending when send returns, but include setup
	// time in their deadlines. A single in-flight request needs no map entry.
	private static var deadlines = new js.lib.Map<Void -> Void, Float>();
	private static var single : Void -> Void;
	private static var alarm : Null<Int>;
	private static var alarmAt : Float;

	private static function arm(deadline : Float) : Void {
		alarmAt = deadline;
		alarm = Browser.window.setTimeout(checkDeadlines, Math.ceil(Math.max(0, deadline - Browser.window.performance.now())));
	}

	private static function shareAlarm() : Void {
		if (single != null) {
			deadlines.set(single, alarmAt);
			single = null;
		}
	}

	private static function watchRequest(expire : Void -> Void, deadline : Float) : Void {
		if (alarm == null) {
			single = expire;
			arm(deadline);
		} else {
			shareAlarm();
			deadlines.set(expire, deadline);
			// A nested send may have returned before its caller.
			if (deadline < alarmAt) {
				Browser.window.clearTimeout(alarm);
				arm(deadline);
			}
		}
	}

	private static function checkDeadlines() : Void {
		shareAlarm();
		alarm = null;
		var now = Browser.window.performance.now();
		var next = Math.POSITIVE_INFINITY;
		var due = [];
		deadlines.forEach(function(deadline, expire, _) {
			if (deadline <= now) {
				deadlines.delete(expire);
				due.push(expire);
			}
			else if (deadline < next) next = deadline;
		});
		if (next != Math.POSITIVE_INFINITY) arm(next);
		for (expire in due) {
			// Each callback checks handled: an earlier one can finish a sibling.
			try expire() catch (e : Dynamic) {
				Browser.window.setTimeout(function() throw e, 0);
			}
		}
	}

	private static function unwatchRequest(expire : Void -> Void) : Void {
		if (single == expire) single = null;
		else if (!deadlines.delete(expire) || deadlines.size != 0) return;
		Browser.window.clearTimeout(alarm);
		alarm = null;
	}
	#end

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

	// The legacy parser leaves these path/query characters untouched. Keep
	// the original path (including dot segments), not URL.pathname's normalization.
	private static var plainHttpUrl = new js.lib.RegExp("^(https?:)//([a-z0-9.-]{1,255})(?::([0-9]{1,5}))?(/[a-zA-Z0-9_./?&=+~:%-]*)(?:#.*)?$");

	private static function parseUrlToNodeOptions(url : String, ?request : Dynamic = null) : HttpsRequestOptions {
		var plain = plainHttpUrl.exec(url);
		if (plain != null) {
			// The constructor also works on Node releases without URL.parse.
			// Invalid hosts and ports still go through the legacy parser below.
			var parsed = try new js.node.url.URL(url) catch (_ : Dynamic) null;
			if (parsed != null && parsed.hostname == plain[2]) {
				// The native parser validates the port and elides explicit defaults.
				var port = plain[3] != null ? Std.parseInt(plain[3]) : (plain[1] == "https:" ? 443 : 80);
				return {
					protocol: plain[1],
					host: plain[2] + ":" + port,
					hostname: plain[2],
					port: port,
					path: plain[4],
					auth: null
				};
			}
		}
		var options = Url.parse(url);

		var port 	 = options.port == null ? null : Std.parseInt(options.port);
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
	#end

	#if !flow_nodejs
	private static function callbackError(url : String, params : Array<Array<String>>, name : String, e : Dynamic) : Void {
		Native.println("FATAL ERROR: http." + name + " reported: " + e);
		printHttpRequestDetails(url, params);
		Assert.printExnStack("Trace: :");
		Native.callFlowCrashHandlers("[HTTP " + name + "]: " + e);
		#if (js && !nwjs)
		throw e;
		#end
	}
	#end

	public static function httpRequest(url : String, post : Bool, headers : Array<Array<String>>,
		params : Array<Array<String>>, onDataFn : String -> Void, onErrorFn : String -> Void,
		onStatusFn : Int -> Void, ?request : Dynamic = null) : Void {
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

		var queryString = HttpParameters.encode(params);
		if (!post) {
			options.path = appendQuery(options.path, queryString);
			queryString = "";
		}

		var responseHandler = function(response : IncomingMessage) {
			response.setEncoding('utf8');

			if (response.statusCode == 301) {
				// We have to redirect to the correct Location url
				httpRequest(untyped response.headers.location, post, headers, params, onDataFn, onErrorFn, onStatusFn, request);

				return;
			}

			onStatusFn(response.statusCode);

			var rawData = "";
			response.on('error', function(error) {
				onErrorFn(error);
			}).on('data', function(data) {
				rawData += data;
			}).on('end', function(error) {
				if (response.statusCode >= 200 && response.statusCode < 400)
					onDataFn(rawData);
				else
					onErrorFn(rawData);
			});
		};
		if (options.protocol == "https:") {
			request = Https.request(options, responseHandler);
		} else {
			request = Http.request(options, responseHandler);
		}

		request.on('error', function(error) {
			onStatusFn(0);
			onErrorFn(error.message);
		});

		request.write(queryString);
		request.end();
		#else
		#if js
		if (!XMLHttpRequestOverriden) overrideXMLHttpRequest();

		if (!post && isBinflow(url) && Util.getParameter("arraybuffer") != "0") {
			doBinflowHttpRequest(appendQuery(url, HttpParameters.encode(params)), onDataFn, onErrorFn, null, onStatusFn, headers);
			return;
		}
		#end

		var handled = false;	// Whether the request has already completed, failed or timed out

#if js
		var http = new haxe.Http(url);
		var query = HttpParameters.encode(params);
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
		#if nwjs
		var timeoutInspector = haxe.Timer.delay(checkTimeout, TimeoutInterval);
		#else
		var deadline = Browser.window.performance.now() + TimeoutInterval;
		var watching = false;
		#end
#else
		var http = new haxe.Http(url);
		http.cnxTimeout = TimeoutInterval / 1000.0 // ms to seconds;
#end

		function finish(fn : String -> Void, value : String, name : String) {
			if (handled) return;
			handled = true;
			#if nwjs
			timeoutInspector.stop();
			#elseif js
			if (watching) unwatchRequest(checkTimeout);
			#end
			try fn(value) catch (e : Dynamic) callbackError(url, params, name, e);
		}
		http.onData = function(res) finish(onDataFn, res, "onData");
		http.onError = function(err) finish(onErrorFn, err, "onError");

		http.onStatus = function(status: Int) {
			if (!handled) {
				try onStatusFn(status) catch (e : Dynamic) {
					#if (js && !nwjs)
					handled = true;
					if (watching) unwatchRequest(checkTimeout);
					#end
					callbackError(url, params, "onStatus", e);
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
			#else
			if (!hasHeader(headers, "content-type"))
				headers = headers.concat([["Content-Type", "application/x-www-form-urlencoded"]]);
			#end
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
		if (post && query != "" && !hasHeader(headers, "content-type"))
			http.setHeader("Content-Type", "application/x-www-form-urlencoded");
		http.async = true;
		#end

		#if nwjs
		// HttpNodeJs reconstructs the path from pathname alone, dropping existing queries.
		var options = parseUrlToNodeOptions(http.url, request);
		options.method = post ? "POST" : "GET";
		options.headers = {};
		for (h in headers) options.headers[h[0]] = h[1];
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
		nodeRequest = options.protocol == "https:" ? Https.request(options, receive) : Http.request(options, receive);
		nodeRequest.on('error', function(e) http.onError(e.message));
		if (post && query != "") nodeRequest.write(query);
		nodeRequest.end();
		#elseif js
		try http.request(post) catch (e : Dynamic) {
			// HttpJs handles open failures, but header setup and send can throw.
			if (handled) throw e;
			@:privateAccess http.req = null;
			http.onError(Std.string(e));
			return;
		}
		if (!handled) {
			watching = true;
			watchRequest(checkTimeout, deadline);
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
			var query = HttpParameters.encode(params);
			if (method == "GET") options.path = appendQuery(options.path, query);
			else data = query;
		}
		frameDeleteBody(options, headers, data);

		var responseHandler = function(response : IncomingMessage) {
			response.setEncoding('utf8');

			if (response.statusCode == 301) {
				// We have to redirect to the correct Location url
				httpCustomRequestNative(untyped response.headers.location, method, headers, params, data, responseEncoding, onResponseFn, async, request);

				return;
			}

			var responseHeaders : Array<Array<String>> = new Array();
			for (key in response.headers.keys()) {
				responseHeaders.push([key, response.headers[key]]);
			}

			var rawData = "";
			response.on('error', function(error) {
				onResponseFn(response.statusCode, error, responseHeaders);
			}).on('data', function(data) {
				rawData += data;
			}).on('end', function(error) {
				onResponseFn(response.statusCode, rawData, responseHeaders);
			});
		};

		if (options.protocol == "https:") {
			request = Https.request(options, responseHandler);
		} else {
			request = Http.request(options, responseHandler);
		}

		request.on('error', function(error) {
			onResponseFn(0, error.message, []);
		});

		request.write(data);
		request.end();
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
				onResponseFn(408, url + ": request timed out", []);
				http.cancel();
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

			doBinflowHttpRequest(appendQuery(url, HttpParameters.encode(params)), onDataFn, onDataFn, null, onStatusFn, headers);
			return;
		}
		#end
		#if (js && !nwjs)
		var deadline = Browser.window.performance.now() + TimeoutInterval;
		var watching = false;
		http.onResponse = function (status: Int, data: String, headers: Array<Array<String>>) {
			if (!handled) {
				handled = true;

				if (watching) unwatchRequest(checkTimeout);
				try onResponseFn(status, data, headers) catch (e : Dynamic) callbackError(url, params, "onResponse", e);

				if (status < 200 || status >= 400) {
					// There was probably an error with the request
					Errors.report("Http request to " + url + " returned status: " + status);
				}
			} else {
				// Ignore error as the request most probably timed out and onError was called already
			}
		}
		#else
		var timeoutInspector = haxe.Timer.delay(checkTimeout, TimeoutInterval);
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
		// Pass the ordered pairs directly rather than allocating a second Haxe parameter list.
		http.requestExt(method == "POST", responseEncoding, params);
		if (!handled) {
			watching = true;
			watchRequest(checkTimeout, deadline);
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
		var finalUrl = method == "GET" ? appendQuery(url, HttpParameters.encode(params)) : url;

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
				xhr.send(HttpParameters.encode(params));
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
		var req = null;

		// Create reusable timeout handling functions
		var timeoutId = null;

		// Function to handle timeout expiration
		var handleTimeout = function() {
			if (!isCompleted && req != null) {
				isCompleted = true;
				req.abort();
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
			var query = HttpParameters.encode(params);
			if (method == "GET") options.path = appendQuery(options.path, query);
			else payload = query;
		}
		frameDeleteBody(options, headers, payload);

		// Track accumulated response data
		var responseData = "";

		// Handle the response
		var responseHandler = function(response : IncomingMessage) {
			// Set text encoding
			response.setEncoding('utf8');

			// Handle redirects
			if (response.statusCode == 301 || response.statusCode == 302) {
				if (timeoutId != null) {
					timeoutId.stop(); // Changed from haxe.Timer.clear(timeoutId)
				}

				var redirectUrl = null;
				// Safely access location header
				var headersObj = response.headers;
				if (headersObj != null && Reflect.hasField(headersObj, "location")) {
					redirectUrl = Reflect.field(headersObj, "location");
				}

				if (redirectUrl != null) {
					// Follow redirect
					httpStreamingRequestNative(
						redirectUrl, method, headers, params, data, responseEncoding,
						onChunkFn, onCompleteFn, onErrorFn, async, timeout
					);
					return; // Exit callback early for redirect
				}
			}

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
			response.on('data', function(chunk : String) {
				if (!isCompleted) {
					// Reset the timeout timer since we received data
					resetTimeout();

					responseData += chunk;
					// Call chunk handler with new data and response headers
					onChunkFn(chunk, responseData.length,
						(Reflect.hasField(headersObj, "content-length") && Reflect.field(headersObj, "content-length") != null) ?
						Std.parseFloat(Reflect.field(headersObj, "content-length")) : 0,
						responseHeaders);
				}
			});

			// Handle completion
			response.on('end', function(_) {
				if (!isCompleted) {
					isCompleted = true;
					// Clear timeout on completion
					clearTimeout();
					onCompleteFn(response.statusCode, responseData, responseHeaders);
				}
			});

			// Handle errors
			response.on('error', function(err) {
				if (!isCompleted) {
					isCompleted = true;
					// Clear timeout on error
					clearTimeout();
					onErrorFn(Std.string(err));
				}
			});
		};

		// Create the request
		var req = null;
		if (options.protocol == "https:") {
			req = Https.request(options, responseHandler);
		} else {
			req = Http.request(options, responseHandler);
		}

		// Handle request errors
		req.on('error', function(err) {
			if (!isCompleted) {
				isCompleted = true;
				if (timeoutId != null) {
					timeoutId.stop(); // Changed from haxe.Timer.clear(timeoutId)
				}
				onErrorFn(Std.string(err));
			}
		});

		// Send the payload if applicable
		if (payload != "") {
			req.write(payload);
		}

		// End the request
		req.end();

		// Return cancellation function
		return function() {
			if (!isCompleted && req != null) {
				req.abort();
				isCompleted = true;
				if (timeoutId != null) {
					timeoutId.stop(); // Changed from haxe.Timer.clear(timeoutId)
				}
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
		
		var payloadName = "Filedata";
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
		#if js

		var xhr: Dynamic = untyped __js__("new XMLHttpRequest()");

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

		var form_data: Dynamic = untyped __js__("new FormData()");

		// Adding parameters to the form_data
		for (param in params) {
			form_data.append(param[0], param[1]);
		}

		// Adding files to the form_data
		for (attachment in attachments) {
			var file = untyped __js__("new File([{}], '{}')", attachment[1], attachment[1]);
			form_data.append(attachment[0], file);
		}

		// Set headers
		for (header in headers) {
			xhr.setRequestHeader(header[0], header[1]);
		}

		xhr.send(form_data);

		#else

		trace("sendHttpRequestWithAttachments not implemented for JavaScript.");

		#end
	}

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
