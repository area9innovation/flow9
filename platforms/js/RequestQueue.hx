import js.lib.Promise;

class RequestQueue {
	private var pendingRequests: Map<String, Promise<String>> = new Map();
	private var blobCache: Map<String, String> = new Map<String, String>();
	private var blobUsage: Map<String, Int> = new Map<String, Int>();

	public function new() {
		// Nothing to initialize there
	}

	// Keep the queue's URL-based sharing policy within each credential mode.
	// A relative URL can refer to a different host after a document base change.
	public static function cacheKey(url : String) : String {
		var absolute = try new js.html.URL(url, js.Browser.document.baseURI).href catch (e : Dynamic) url;
		return haxe.Json.stringify([url, absolute, FlowXhr.httpStarted && FlowXhr.credentialsEnabled]);
	}

	public function request(url: String, headers: Array<Array<String>>, ?key : String): Promise<String> {
		if (key == null) key = cacheKey(url);
		if (blobCache.exists(key)) {
			return new Promise<String>(function(resolve, reject) {
				// Use cached blob
				var blob = blobCache.get(key);
				blobUsage.set(key, blobUsage.get(key) + 1);

				resolve(blob);
			});
		} else if (pendingRequests.exists(key)) {
			// Request already in progress, return existing promise
			return pendingRequests.get(key);
		}

		// Create a new promise and store it in the pending requests map
		var promise = new Promise<String>(function(resolve, reject) {
			// New request to download file
			var blobXhr = new js.html.XMLHttpRequest();
			blobXhr.open("GET", url, true);
			for (header in headers) {
				blobXhr.setRequestHeader(header[0], header[1]);
			}
			
			blobXhr.responseType = js.html.XMLHttpRequestResponseType.BLOB;
			blobXhr.onload = function (oEvent) {
				// Removes request from the download queue
				pendingRequests.remove(key);

				if (blobXhr.status == 200) {
					var type = blobXhr.getResponseHeader("content-type");

					// Adds content to blobs cache
					blobCache.set(key, js.html.URL.createObjectURL(blobXhr.response));
					resolve(blobCache.get(key));
				} else if (blobXhr.status >= 400) {
					// Handle errors
					reject("Request failed: " + blobXhr.status);
				}
			};

			blobXhr.onerror = reject;
			FlowXhr.applyCredentials(blobXhr);
			blobXhr.send(null);
		});

		// Places request into the download queue
		pendingRequests.set(key, promise);

		return promise;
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
		blobCache.clear();
		blobUsage.clear();
	}
}
