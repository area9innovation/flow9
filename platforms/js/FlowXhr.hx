class FlowXhr {
	public static var credentialsEnabled = true;
	// Asset loads historically start using the HTTP setting after the first Flow HTTP request.
	public static var httpStarted = false;

	public static inline function applyCredentials(xhr : js.html.XMLHttpRequest) : Void {
		if (httpStarted) xhr.withCredentials = credentialsEnabled;
	}
}
