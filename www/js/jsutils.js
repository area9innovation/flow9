// Functions from jscommon.js that are needed for custom.js
function mergePredefinedParams(result, predefined) {
	if (typeof predefined == "undefined") {
		return result;
	}
	return predefined.concat(result);

}

function getUrlParameter(name, url, fallbackUrl) {
	return readUrlParameter(name, url, function() { return fallbackUrl; });
}

// Startup only asks for these ASCII names. Match each letter literally or as
// its percent escape, so even an earlier encoded spelling wins. Keep the
// patterns, not the URL, host object, query fields or bundle defaults.
var startupParameterPatterns = (function() {
	var patterns = Object.create(null);
	["name", "slave", "scormAPI", "splashscreen"].forEach(function(name) {
		var pattern = name.replace(/[a-zA-Z]/g, function(letter) {
			var hex = letter.charCodeAt(0).toString(16).replace(/[a-f]/g, function(digit) {
				return "[" + digit + digit.toUpperCase() + "]";
			});
			return "(?:" + letter + "|%" + hex + ")";
		});
		patterns[name] = new RegExp("(?:^|&)" + pattern + "(?:=([^&]*)|&|$)");
	});
	return patterns;
})();

function readUrlParameter(name, url, getFallback) {
	function queryOf(source, allowFieldList) {
		var text = source;
		if (typeof source !== "string") {
			// URL and Location objects expose the unambiguous query even for opaque URLs.
			if (typeof source.href === "string" && typeof source.search === "string") {
				return source.search.substring(1);
			}
			if (typeof source === "object" && Object.prototype.toString.call(source) === "[object URLSearchParams]") {
				return String(source);
			}
			text = String(source);
		}
		var hash = text.indexOf("#");
		if (hash >= 0) text = text.substring(0, hash);
		if (text.charAt(0) === "?") return text.substring(1);
		// For a host string, '=' or '&' before
		// any path/query marker also starts a field list: "ui:theme=dark&name=a?b".
		// Page and script URL inputs never contribute fields from their paths.
		if (allowFieldList) {
			var first = text.search(/[=?&/]/);
			if (first < 0 || text.charAt(first) === "=" || text.charAt(first) === "&") return text;
		}
		var question = text.indexOf("?");
		return question < 0 ? "" : text.substring(question + 1);
	}

	function decodeName(key) {
		if (!/[%+]/.test(key)) return key;
		try {
			return decodeURIComponent(key.replace(/\+/g, " "));
		} catch (e) {
			// Match the Flow reader's treatment of malformed escapes in a component.
			return key;
		}
	}

	// Compare decoded names, but keep the first explicit value raw, even if it is empty.
	var pattern = typeof name === "string" && startupParameterPatterns[name];
	for (var i = 0; i < 2; i++) {
		var source = i === 0 ? url || window.location.href : getFallback();
		if (!source) continue;
		var query = queryOf(source, i === 1);
		if (!query) continue;
		if (pattern) {
			var match = pattern.exec(query);
			if (match) return match[1] || "";
			continue;
		}
		var fields = query.split("&");
		for (var j = 0; j < fields.length; j++) {
			var field = fields[j];
			if (!field) continue;
			var equals = field.indexOf("=");
			var key = equals < 0 ? field : field.substring(0, equals);
			if (decodeName(key) === name) return equals < 0 ? "" : field.substring(equals + 1);
		}
	}

	if (typeof predefinedBundleParams != "undefined") {
		// Match the last-value precedence used when Flow reads the merged pairs.
		for (var k = predefinedBundleParams.length - 1; k >= 0; k--) {
			var item = predefinedBundleParams[k];
			if (Array.isArray(item) && item.length == 2 && item[0] == name) {
				return item[1];
			}
		}
	}
	return "";
}
