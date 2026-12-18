class FlowXhr {
	public static var credentialsEnabled(default, set) = true;
	// Asset loads historically start using the HTTP setting after the first Flow HTTP request.
	public static var httpStarted(default, set) = false;
	// A glTF may fetch dependent files after its manifest. Only cache the parsed model
	// if one credential mode was in effect throughout the load.
	public static var credentialVersion(default, null) = 0;

	static function set_credentialsEnabled(value : Bool) : Bool {
		if (httpStarted && value != credentialsEnabled) credentialVersion++;
		return credentialsEnabled = value;
	}

	static function set_httpStarted(value : Bool) : Bool {
		if (credentialsEnabled && value != httpStarted) credentialVersion++;
		return httpStarted = value;
	}

	public static inline function applyCredentials(xhr : js.html.XMLHttpRequest) : Void {
		if (httpStarted) xhr.withCredentials = credentialsEnabled;
	}
}
