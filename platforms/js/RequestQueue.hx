import js.lib.Promise;
import js.html.Blob;

private typedef QueuedPicture = { result : Promise<Blob>, keep : Bool };

class RequestQueue {
	private var pendingRequests: Map<String, Promise<String>> = new Map();
	private var blobCache: Map<String, String> = new Map<String, String>();
	private var blobUsage: Map<String, Int> = new Map<String, Int>();
	private var pictures = new js.lib.Map<String, QueuedPicture>();
	private var keptPictures : Array<String> = [];

	public function new() {
		// Nothing to initialize there
	}

	public function request(url: String, headers: Array<Array<String>>): Promise<String> {
		if (blobCache.exists(url)) {
			return new Promise<String>(function(resolve, reject) {
				// Use cached blob
				var blob = blobCache.get(url);
				blobUsage.set(url, blobUsage.get(url) + 1);

				resolve(blob);
			});
		} else if (pendingRequests.exists(url)) {
			// Request already in progress, return existing promise
			return pendingRequests.get(url);
		}

		var promise = download(url, headers).then(function(xhr) {
			pendingRequests.remove(url);
			var blob = js.html.URL.createObjectURL(xhr.response);
			blobCache.set(url, blob);
			return blob;
		}, function(error) : String {
			pendingRequests.remove(url);
			throw error;
		});
		pendingRequests.set(url, promise);
		return promise;
	}

	// Share the response, not an object URL whose lifetime belongs to a widget.
	// Header order matters for repeated fields. Never coalesce across credential modes.
	public function requestPicture(url : String, headers : Array<Array<String>>, keep : Bool) : Promise<Blob> {
		var absolute = try new js.html.URL(url, js.Browser.document.baseURI).href catch (e : Dynamic) url;
		var key = haxe.Json.stringify({url: absolute, headers: headers, credentials: FlowXhr.httpStarted && FlowXhr.credentialsEnabled});
		var queue = pictures;
		var previous = queue.get(key);
		if (previous != null) {
			if (keep) previous.keep = true;
			return previous.result;
		}
		var entry : QueuedPicture = { result: null, keep: keep };
		entry.result = download(url, headers).then(function(xhr) : Blob {
			var policy = xhr.getResponseHeader("Cache-Control");
			if (!entry.keep || queue != pictures || (policy != null && ~/(^|,)\s*no-store\s*(,|$)/i.match(policy))) {
				queue.delete(key);
			} else {
				// Bound explicit keeps independently of in-flight consumers.
				if (keptPictures.length >= 50) queue.delete(keptPictures.shift());
				keptPictures.push(key);
			}
			return xhr.response;
		}, function(error) : Blob {
			queue.delete(key);
			throw error;
		});
		queue.set(key, entry);
		return entry.result;
	}

	private static function download(url : String, headers : Array<Array<String>>) : Promise<js.html.XMLHttpRequest> {
		return new Promise(function(resolve, reject) {
			// New request to download file
			var blobXhr = new js.html.XMLHttpRequest();
			blobXhr.open("GET", url, true);
			for (header in headers) {
				blobXhr.setRequestHeader(header[0], header[1]);
			}
			
			blobXhr.responseType = js.html.XMLHttpRequestResponseType.BLOB;
			blobXhr.onload = function () {
				if (blobXhr.status == 200) resolve(blobXhr);
				else reject("Request failed: " + blobXhr.status);
			};

			blobXhr.onerror = blobXhr.onabort = reject;
			FlowXhr.applyCredentials(blobXhr);
			blobXhr.send(null);
		});
	}

	public function removeBlobUsage(url: String, keepInRequestCache : Bool) {
		var cnt = blobUsage.get(url);
		if (cnt > 1) {
			// Count usages of the blob
			blobUsage.set(url, cnt - 1);
		} else {
			if (keepInRequestCache) {
				blobUsage.set(url, 0);
			} else {
				// Removes info about images usage from the caches
				blobCache.remove(url);
				blobUsage.remove(url);
			}
		}
	}

	public function clearCache() {
		pictures = new js.lib.Map();
		keptPictures = [];
		blobCache.clear();
		blobUsage.clear();
	}
}
