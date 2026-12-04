// Functions from jscommon.js that are needed for custom.js
function mergePredefinedParams(result, predefined) {
	if (typeof predefined == "undefined") {
		return result;
	}
	return predefined.concat(result);

}

function getUrlParameter(name, url, fallbackUrl) {
	// Keep bootstrap values raw. The first explicit field wins, even if it is empty.
	var sources = [url || window.location.href, fallbackUrl];
	for (var i = 0; i < sources.length; i++) {
		if (!sources[i]) continue;
		var query = sources[i].split("#", 1)[0];
		var fields = query.substring(query.indexOf("?") + 1).split("&");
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
