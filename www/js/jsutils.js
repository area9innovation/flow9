// Functions from jscommon.js that are needed for custom.js
function mergePredefinedParams(result, predefined) {
	if (typeof predefined == "undefined") {
		return result;
	}
	return predefined.concat(result);

}

function getUrlParameter(name, url, fallbackUrl) {
	function queryOf(source, allowFieldList) {
		// URL and Location objects expose the unambiguous query even for opaque URLs.
		if (typeof source.href === "string" && typeof source.search === "string") {
			return source.search.substring(1);
		}
		if (typeof source === "object" && Object.prototype.toString.call(source) === "[object URLSearchParams]") {
			return String(source);
		}
		var text = String(source).split("#", 1)[0];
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

	// Keep bootstrap values raw. The first explicit field wins, even if it is empty.
	var sources = [url || window.location.href, fallbackUrl];
	for (var i = 0; i < sources.length; i++) {
		var source = sources[i];
		if (!source) continue;
		var query = queryOf(source, i === 1);
		if (!query) continue;
		var fields = query.split("&");
		for (var j = 0; j < fields.length; j++) {
			var field = fields[j];
			if (field === name) return "";
			if (field.indexOf(name + "=") === 0) return field.substring(name.length + 1);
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
