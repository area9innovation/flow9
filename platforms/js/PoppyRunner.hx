class PoppyRunner {
	public static function windowsExecutable() : String {
		#if (js && (flow_nodejs || nwjs))
		var process = js.Node.process;
		var path = process.env["PATH"];
		if (process.platform == "win32" && path != null) {
			for (entry in path.split(";")) {
				var dir = StringTools.replace(entry, '"', "");
				if (dir == "") continue;
				// An actual executable earlier on PATH already works with startProcess.
				if (js.node.Fs.existsSync(js.node.Path.join(dir, "flowcpp.exe")) ||
					js.node.Fs.existsSync(js.node.Path.join(dir, "flowcpp.com"))) return "";
				if (js.node.Fs.existsSync(js.node.Path.join(dir, "flowcpp.bat"))) {
					var runner = js.node.Path.resolve(dir, "../platforms/qt/bin/windows/QtByteRunner.exe");
					return js.node.Fs.existsSync(runner) ? runner : "";
				}
			}
		}
		#end
		return "";
	}
}
