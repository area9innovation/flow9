class PoppyRunner {
	#if (js && (flow_nodejs || nwjs))
	private static function searchDirectories() : Array<String> {
		var process = js.Node.process;
		var dirs = [];
		if (process.env["NoDefaultCurrentDirectoryInExePath"] == null) dirs.push(process.cwd());
		var path = process.env["PATH"];
		if (path == null) return dirs;
		var start = 0;
		while (start < path.length) {
			// Like libuv, skip semicolons inside a quoted entry before looking for the separator.
			var quote = path.charAt(start);
			var quoted = quote == '"' || quote == "'";
			var close = quoted ? path.indexOf(quote, start + 1) : start;
			var end = close < 0 ? path.length : path.indexOf(";", close);
			if (end < 0) end = path.length;
			var dir = path.substring(quoted ? start + 1 : start, end);
			if (quoted && StringTools.endsWith(dir, quote)) dir = dir.substr(0, dir.length - 1);
			if (dir != "") dirs.push(dir);
			start = end + 1;
		}
		return dirs;
	}

	private static function isFile(path : String) : Bool {
		try { return js.node.Fs.statSync(path).isFile(); } catch (_ : Dynamic) { return false; }
	}
	#end

	public static function windowsExecutable() : String {
		#if (js && (flow_nodejs || nwjs))
		if (js.Node.process.platform == "win32") {
			for (entry in searchDirectories()) {
				// Resolve before joining a filename: on Windows "C:" is drive-relative, not "C:\\".
				var dir = js.node.Path.resolve(entry);
				// An actual executable found first already works with startProcess.
				if (isFile(js.node.Path.join(dir, "flowcpp.com")) || isFile(js.node.Path.join(dir, "flowcpp.exe"))) return "";
				if (isFile(js.node.Path.join(dir, "flowcpp.bat"))) {
					var runner = js.node.Path.resolve(dir, "../platforms/qt/bin/windows/QtByteRunner.exe");
					return isFile(runner) ? runner : "";
				}
			}
		}
		#end
		return "";
	}
}
