#if (flow_nodejs || nwjs)
import js.node.Fs;
#end

#if flash
typedef FlowFile = flash.net.FileReference;
#else
typedef FlowFile = Dynamic; // cannot use js.html.File, because can be sliced to js.html.Blob
#end


class FlowFileSystem {

	public static function createTempFile(name : String, content0 : String) : FlowFile {
		var content = content0;
		if (Platform.isSafari && content0.indexOf("å") != -1) {
			// https://trello.com/c/OM0aYCKj/9362-deploying-packages-in-safari-corrupts-the-content
			content = StringTools.replace(content0, "å",  "å\u200b");
		} else if (Platform.isIE || Platform.isEdge) {
			// https://trello.com/c/sbSCtJQD/10221-content-package-deployment-impossible-with-microsoft-edge
			var blob = new js.html.Blob([content], { });
			return blob2file(name, blob);
		}

		return new js.html.File([content], name);
	}

	public static function makeFileByBlobUrl(url : String, name : String, onFile : FlowFile -> Void, onError : String -> Void) : Void {
		try {
			var xhr = new js.html.XMLHttpRequest();
			xhr.open("GET", url, true);
			xhr.responseType = BLOB;
			xhr.onloadend = function() {
				if (xhr.status != 200) {
					onError(xhr.status == 0 ? "File request did not complete" : "File request returned HTTP " + xhr.status);
					return;
				}
				var file;
				try {
					file = new js.html.File([xhr.response], name);
				} catch (e : Dynamic) {
					onError(Std.string(e));
					return;
				}
				onFile(file);
			};
			xhr.send();
		} catch (e : Dynamic) {
			onError(Std.string(e));
		}
	}

	// to change Blob to File
	private static function blob2file(name : String, jsBlob : js.html.Blob) : FlowFile {
		var file2 =
			untyped __js__("
				Object.assign(jsBlob, {
					lastModified: Date.now(),
					lastModifiedDate: Date.now(),
					name: name,
					webkitRelativePath: '',
					prototype: Object.getPrototypeOf(File),
					__proto__: File,
				})
			");

		return file2;
	}

	public static function createDirectory(dir : String) : String {
		try {
			#if sys
			sys.FileSystem.createDirectory(dir);
			#elseif (js && (flow_nodejs || nwjs))
			Fs.mkdirSync(dir);
			#end
			return "";
		} catch (e : Dynamic) {
			return Std.string(e);
		}
	}

	public static function deleteDirectory(dir : String) : String {
		try {
			#if sys
			sys.FileSystem.deleteDirectory(dir);
			#elseif (js && (flow_nodejs || nwjs))
			Fs.rmdirSync(dir);
			#end
			return "";
		} catch (e : Dynamic) {
			return Std.string(e);
		}
	}

	public static function deleteFile(file : String) : String {
		try {
			#if sys
			sys.FileSystem.deleteFile(file);
			#elseif (js && (flow_nodejs || nwjs))
			Fs.unlinkSync(file);
			#end
			return "";
		} catch (e : Dynamic) {
			return Std.string(e);
		}
	}

	public static function renameFile(old : String, newName : String) : String {
		try {
			#if sys
			sys.FileSystem.rename(old, newName);
			#elseif (js && (flow_nodejs || nwjs))
			Fs.renameSync(old, newName);
			#end
			return "";
		} catch (e : Dynamic) {
			return Std.string(e);
		}
	}

	public static function fileExists(file : String) : Bool {
		try {
			#if sys
			return sys.FileSystem.exists(file);
			#elseif (js && (flow_nodejs || nwjs))
			var stats = Fs.statSync(file);
			return stats != null;
			#else
			return false;
			#end
		} catch (e : Dynamic) {
			return false;
		}
	}

	public static function isDirectory(dir : String) : Bool {
		try {
			#if sys
			return sys.FileSystem.isDirectory(dir);
			#elseif (js && (flow_nodejs || nwjs))
			var stats = Fs.statSync(dir);
			if (stats != null)
			  return stats.isDirectory();
			else
			  return false;
			#else
			return false;
			#end
		} catch (e : Dynamic) {
			return false;
		}
	}

	public static function readDirectory(dir : String) : FlowArray<String> {
		var d = new FlowArray();
		try {
			#if sys
			d = sys.FileSystem.readDirectory(dir);
			#elseif (js && (flow_nodejs || nwjs))
			d = Fs.readdirSync(dir);
			#end
			return d;
		} catch (e : Dynamic) {
			return d;
		}
	}

	public static function fileSize(file : String) : Float {
		try {
			#if sys
			return sys.FileSystem.stat(file).size;
			#elseif (js && (flow_nodejs || nwjs))
			var stats = Fs.statSync(file);
			if (stats != null)
			  return stats.size;
			else
			  return 0.0;
			#else
			return 0.0;
			#end
		} catch (e : Dynamic) {
			return 0.0;
		}
	}

	public static function fileModified(file : String) : Float {
		try {
			#if sys
			return sys.FileSystem.stat(file).mtime.getTime();
			#elseif (js && (flow_nodejs || nwjs))
			var stats = Fs.statSync(file);
			if (stats != null)
			  return stats.mtime.getTime();
			else
			  return 0.0;
			#else
			return 0.0;
			#end
		} catch (e : Dynamic) {
			return 0.0;
		}
	}

	public static function resolveRelativePath(dir : String) : String {
		try {
			#if sys
			return sys.FileSystem.fullPath(dir);
			#elseif (js && (flow_nodejs || nwjs))
			if (StringTools.startsWith(dir, "~"))
				return js.node.Os.homedir() + dir.substr(1);

			return Fs.realpathSync(dir);
			#else
			return dir;
			#end
		} catch (e : Dynamic) {
			return dir;
		}
	}

	public static function getFileByPath(path : String) : Dynamic {
		var d : Dynamic = 1;
		return d;
	}

	private static function normalizeFileType(fileType : String) : String {
		var type = StringTools.trim(fileType).toLowerCase();
		return switch (type) {
			case "*", "*.*", ".*", "*.": "*";
			case "", ".": "";
			default:
				if (type.charAt(0) == "*" && type.charAt(1) == ".") type.substring(1)
				else if (type.charAt(0) == "." || type.indexOf("/") >= 0) type
				else "." + type;
		};
	}

	private static function matchesExtension(fileName : String, extensions : Array<String>, compound : Array<String>) : Bool {
		var name = fileName.toLowerCase();
		var dot = name.lastIndexOf(".");
		if (dot >= 0 && extensions.indexOf(name.substring(dot)) >= 0) return true;
		for (suffix in compound) {
			if (StringTools.endsWith(name, suffix)) return true;
		}
		return false;
	}

	private static function matchesMimeType(mime : String, types : Array<String>, prefixes : Array<String>) : Bool {
		if (mime == "") return false;
		var params = mime.indexOf(";");
		mime = StringTools.trim(params < 0 ? mime : mime.substring(0, params)).toLowerCase();
		if (types.indexOf(mime) >= 0) return true;
		for (prefix in prefixes) {
			if (StringTools.startsWith(mime, prefix)) return true;
		}
		return false;
	}

	public static function checkFilesReady(jsFileInput : Dynamic, maxFiles : Int, fileTypes : Array<String>, callback : Array<Dynamic> -> Void, nAttempt : Int) : Void {
		var files : js.html.FileList = jsFileInput.files;
		if (files.length == 0 && nAttempt <= 10) {
			haxe.Timer.delay(function() {
				checkFilesReady(jsFileInput, maxFiles, fileTypes, callback, nAttempt + 1);
			}, 100);
		} else {
			var allFilesAllowed = fileTypes.length == 0;
			var extensions = [], compound = [];
			var mimeTypes = [], mimePrefixes = [];
			// Only compound suffixes like .tar.gz need full-name comparisons.
			for (fileType in fileTypes) {
				var type = normalizeFileType(fileType);
				if (type == "*") {
					allFilesAllowed = true;
					break;
				}
				if (type == "") continue;
				if (type.charAt(0) == ".") {
					if (type.indexOf(".", 1) >= 0) compound.push(type);
					else extensions.push(type);
				} else if (StringTools.endsWith(type, "/*")) {
					mimePrefixes.push(type.substring(0, type.length - 1));
				} else {
					mimeTypes.push(type);
				}
			}
			var checkExtension = extensions.length > 0 || compound.length > 0;
			var checkMime = mimeTypes.length > 0 || mimePrefixes.length > 0;
			var fls : Array<js.html.File> = [];

			for (idx in 0...Math.floor(Math.min(files.length, maxFiles))) {
				var file = files[idx];
				if (!allFilesAllowed) {
					var name = file.name;
					var matches = (checkExtension && matchesExtension(name, extensions, compound))
						|| (checkMime && matchesMimeType(file.type, mimeTypes, mimePrefixes));
					if (!matches) {
						trace('Invalid file selected: "' + name + '"');
						continue;
					}
				}
				fls.push(file);
			}
			callback(fls);
			js.Browser.document.body.removeChild(jsFileInput);
		}
	}

	public static function openFileDialog(maxFiles : Int, fileTypes : Array<String>, callback : Array<Dynamic> -> Void) : Void {
		#if flash

		var fileReference = new flash.net.FileReferenceList();

		fileReference.addEventListener(flash.events.Event.SELECT, function(e) {
			var selectedFile : flash.net.FileReference = e.target;

			callback(fileReference.fileList.slice(0, maxFiles));
		});

		var fTypes = "";
		for(fType in fileTypes) {
			fTypes += fType + ";";
		}

		fileReference.browse([new flash.net.FileFilter(fTypes, fTypes)]);

		#elseif (js && !flow_nodejs)

		// Appending JSFileInput element to the DOM need only for Safari 5.1.7 & IE11 browsers.
		// If we don't append it, calling function 'click()' failed on these browsers.
		var jsFileInput : Dynamic = js.Browser.document.body.appendChild(js.Browser.document.createElement("INPUT"));
		jsFileInput.type = "file";
		jsFileInput.style.visibility = "hidden";
		if (maxFiles != 1) {
			jsFileInput.multiple = true;
		}

		var types = fileTypes.map(normalizeFileType).filter(function(type) { return type != ""; });
		jsFileInput.accept = types.indexOf("*") != -1 ? "" : types.join(",");
		jsFileInput.value = ""; // force onchange event for the same path

		jsFileInput.onchange = function(e : Dynamic) {
			jsFileInput.onchange = null;
			checkFilesReady(jsFileInput, maxFiles, fileTypes, callback, 0);
		};

		// workaround for case when cancel was pressed and onchange isn't fired
		var onFocus : Dynamic = null;
		onFocus = function(e : Dynamic) {
			js.Browser.window.removeEventListener("focus", onFocus);
			if (Platform.isMobile) {
				js.Browser.window.removeEventListener("mousemove", onFocus);
				js.Browser.window.removeEventListener("pointermove", onFocus);
			}

			// onfocus is fired before the change of jsFileInput value
			haxe.Timer.delay(function() {
				jsFileInput.dispatchEvent(new js.html.Event("change"));
			}, 500);
		}
		js.Browser.window.addEventListener("focus", onFocus);
		if (Platform.isMobile) {
			js.Browser.window.addEventListener("mousemove", onFocus);
			js.Browser.window.addEventListener("pointermove", onFocus);
		}

		jsFileInput.click();
		#end
	}

	public static function fileName(file : FlowFile) : String {
		#if js
		if (untyped file.name == undefined) {
			return "blob";
		}
		#end
		return file.name;
	}

	public static function fileType(file : FlowFile) : String {
		#if js
		if (file.type == "") {
			return "application/octet-stream";
		}
		return file.type;
		#elseif flash
		return file.type;
		#else
		return "";
		#end
	}

	public static function fileSizeNative(file : FlowFile) : Float {
		return file.size;
	}

	public static function fileModifiedNative(file : FlowFile) : Float {
		#if (js && !flow_nodejs)
		return file.lastModified;
		#elseif flash
		return file.modificationDate.getTime();
		#else
		return 0.0;
		#end
	}

	public static function fileSlice(file : FlowFile, offset : Int, end : Int) : FlowFile {
		#if (js && !flow_nodejs)
		return file.slice(offset, end);
		#elseif flash
		// No ability to slice file for flash target
		return file;
		#else
		return file;
		#end
	}

	public static function readFile(file : FlowFile, readAs : String, onData : String -> Void, onError : String -> Void) : Void {
		readFileEnc(file, readAs, "UTF8", onData, onError);
	}

	#if (js && !flow_nodejs)
	private static function decodeAutoText(buffer : js.lib.ArrayBuffer) : String {
		// FileReader.readAsText gives a Unicode BOM precedence over the requested encoding.
		var bytes = new js.lib.Uint8Array(buffer);
		if (bytes.length >= 2) {
			if (bytes[0] == 0xFF && bytes[1] == 0xFE) return new js.html.TextDecoder("utf-16le").decode(buffer);
			if (bytes[0] == 0xFE && bytes[1] == 0xFF) return new js.html.TextDecoder("utf-16be").decode(buffer);
		}
		if (bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
			return new js.html.TextDecoder("utf-8").decode(buffer);
		}
		try {
			return new js.html.TextDecoder("utf-8", {fatal: true}).decode(buffer);
		} catch (e : Dynamic) {
			return new js.html.TextDecoder("windows-1252").decode(buffer);
		}
	}
	#end

	public static function readFileEnc(file : FlowFile, readAs : String, encoding: String, onData : String -> Void, onError : String -> Void) : Void {
		#if flash
		file.load();

		file.addEventListener(flash.events.Event.COMPLETE, function (e : flash.events.Event) {
			switch (readAs : String) {
				case "data": onData(file.data.toString());
				case "uri":  onData(file.data.toString()); // Data URI building is not supported in flash

				// TODO add support for other encodings for flash target if needed.
				default: onData(file.data.readUTF());
			}
		});

		#elseif (js && !flow_nodejs)
		var autoText = readAs == "text" && encoding == "auto";
		if (autoText && js.Syntax.typeof(js.html.TextDecoder) == "undefined") {
			// Older browsers can only select the decoder through FileReader. Retry sequentially.
			readFileEnc(file, "text", "UTF8", function(text) {
				if (text.indexOf("\uFFFD") == -1) onData(text);
				else readFileEnc(file, "text", "CP1252", onData, onError);
			}, onError);
			return;
		}

		var reader = new js.html.FileReader();
		reader.onerror = function() { onError("Cannot read given file: " + reader.error.name); };
		reader.onabort = function() { onError("File read aborted"); };
		reader.onload = function() {
			if (autoText) {
				var text;
				try {
					text = decodeAutoText(reader.result);
				} catch (e : Dynamic) {
					onError(Std.string(e));
					return;
				}
				onData(text);
			} else {
				onData(reader.result);
			}
		};
		switch (readAs) {
			case "text" if (autoText): reader.readAsArrayBuffer(file);
			case "data": reader.readAsBinaryString(file);
			case "uri":  reader.readAsDataURL(file);
			default:     reader.readAsText(file, encoding);
		}
		#end
	}

	public static function saveFileClient(filename : String, data : Dynamic, type : String) {
		#if (js && !flow_nodejs)
			saveNativeFileClient(filename, new js.html.Blob(Std.isOfType(data, Array) ? data : [data], { type: type }));
		#end
	}

	public static function saveNativeFileClient(filename : String, file : Dynamic) {
		#if (js && !flow_nodejs)
			untyped __js__("
				if (window.navigator.msSaveOrOpenBlob) {
					// IE10+
					window.navigator.msSaveOrOpenBlob(file, filename);
				} else { // Others
					var a = document.createElement('a'),
							url = URL.createObjectURL(file);
					a.href = url;
					a.download = filename;
					document.body.appendChild(a);
					a.click();
					setTimeout(function() {
						document.body.removeChild(a);
						window.URL.revokeObjectURL(url);
					}, 0);
				}
			");
		#end
	}
}
