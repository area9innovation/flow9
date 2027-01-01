# Runtime security sweep — coverage

The weekly runtime security sweep reads a bounded slice of the standing
runtime and library code, so that over months the exposed surface is
covered once and then kept.

This file is a record of **which paths were read and when**. It holds paths
and dates only. It never records what was found: this repository is public,
and a list of suspected defects with file and line is a map. Anything the
sweep finds goes to the run log of the routine instead, and a fix waits for
a person's decision in its own pull request.

The surface is read highest-exposure first:

1. input fed by the network or a document — binary and text decoders,
   `lib/formats/**`, image and font loaders;
2. the bytecode loader and the JIT;
3. the browser runtime, `platforms/js/**`;
4. server natives and libraries;
5. the PHP files under `www/`, the compile server and the LSP.

## Covered

### 2026-10-20 — slice 1: binary, text and image decoders fed by network or document

- `lib/text/binary.flow`
- `lib/formats/base64.flow`
- `lib/formats/ini.flow`
- `lib/formats/csv.flow`
- `lib/formats/xml.flow`
- `lib/formats/json/json.flow`
- `lib/formats/json/json_parse.flow`
- `lib/formats/json/json_compact.flow`
- `lib/formats/email/email.flow`
- `platforms/common/cpp/utils/base64.cpp`
- `platforms/common/cpp/utils/base64.h`
- `platforms/common/cpp/core/Utf8.cpp`
- `platforms/common/cpp/gl-gui/ImageLoader.cpp`
- `platforms/common/cpp/gl-gui/ImageLoader.h`
- `platforms/common/cpp/font/TextFont.cpp`
- `platforms/js/JSBinflowBuffer.hx`

Read in part, only where the files above led into them, and so **not**
counted as covered — a later slice takes them whole:
`platforms/common/cpp/gl-gui/GLRenderer.cpp`,
`platforms/common/cpp/utils/AbstractHttpSupport.cpp`,
`platforms/common/haxe/HaxeRuntime.hx`, `platforms/js/Native.hx`,
`platforms/js/HttpSupport.hx`, `lib/string.flow`.

### 2026-10-29 — slice 2: document-fed markup, URL and MIME decoders; the font curve helper

- `lib/formats/css/parse_css.flow`
- `lib/formats/comap.flow`
- `lib/formats/comap2.flow`
- `lib/formats/html/form2html.flow`
- `lib/formats/html/html.flow`
- `lib/formats/html/html2md.flow`
- `lib/formats/html/html2text.flow`
- `lib/formats/html/html_node.flow`
- `lib/formats/html/html_parse.flow`
- `lib/formats/html/parser/html_parser.flow`
- `lib/formats/json/json_utils.flow`
- `lib/formats/mathml.flow`
- `lib/formats/mime/mime_types.flow`
- `lib/formats/svg/svg.flow`
- `lib/formats/svg/svgpath.flow`
- `lib/formats/uri/uri.flow`
- `lib/formats/uri2/uri2.flow`
- `lib/formats/uri3/uri3.flow`
- `lib/formats/webvtt/webvtt.flow`
- `lib/text/gringo/dcode_lib.flow`
- `platforms/common/cpp/font/BezierUtils.cpp`
- `platforms/common/cpp/font/BezierUtils.h`
- `platforms/common/cpp/font/TextFont.h`
- `platforms/java/com/area9innovation/flow/FlowRuntime.java`
- `platforms/java/com/area9innovation/flow/Struct.java`

Read in part, only where the files above led into them, and so **not**
counted as covered — a later slice takes them whole:
`platforms/java/com/area9innovation/flow/Native.java`,
`platforms/common/cpp/core/Natives.cpp`,
`lib/formats/html/html2form.flow`, `lib/net/url.flow`.

### 2026-11-05 — slice 3: area 2, the bytecode loader, the JIT and the core runtime

The whole of `platforms/common/cpp/core/`, taken as one slice because the
loader, the interpreter, the allocator, the collector and the JIT read the
same lengths and indices and only make sense read together.

- `platforms/common/cpp/core/ByteCodeRunner.cpp`
- `platforms/common/cpp/core/ByteCodeRunner.h`
- `platforms/common/cpp/core/ByteMemory.cpp`
- `platforms/common/cpp/core/ByteMemory.h`
- `platforms/common/cpp/core/char_traits_fix.h`
- `platforms/common/cpp/core/CodeMemory.cpp`
- `platforms/common/cpp/core/CodeMemory.h`
- `platforms/common/cpp/core/CommonTypes.h`
- `platforms/common/cpp/core/GarbageCollector.cpp`
- `platforms/common/cpp/core/GarbageCollector.h`
- `platforms/common/cpp/core/HeapWalker.cpp`
- `platforms/common/cpp/core/HeapWalker.h`
- `platforms/common/cpp/core/JitProgram.cpp`
- `platforms/common/cpp/core/JitProgram.h`
- `platforms/common/cpp/core/MemoryArea.cpp`
- `platforms/common/cpp/core/MemoryArea.h`
- `platforms/common/cpp/core/nativefunction.h`
- `platforms/common/cpp/core/Natives.cpp`
- `platforms/common/cpp/core/NativeProgram.h`
- `platforms/common/cpp/core/opcodes.h`
- `platforms/common/cpp/core/RunnerMacros.h`
- `platforms/common/cpp/core/STLHelpers.h`
- `platforms/common/cpp/core/Utf32.cpp`
- `platforms/common/cpp/core/win_mman.c`
- `platforms/common/cpp/core/win_mman.h`

`platforms/common/cpp/core/Utf8.cpp` was covered in slice 1; parts of it were
read again here where this slice led into them, and it stays covered.

### 2026-11-20 — slice 4: the rest of the document-fed decoders and emitters in `lib/formats/**`

This slice closes area 1 on the flow side: the parsers, the generated parser
tables and the string emitters that a document or a network peer reaches.

- `lib/formats/css/css.flow`
- `lib/formats/css/css_pegop.flow`
- `lib/formats/css/cssterm.flow`
- `lib/formats/css/stylesheet.flow`
- `lib/formats/dom/conversion/css2string.flow`
- `lib/formats/dom/conversion/element2xml.flow`
- `lib/formats/dom/conversion/xml2string.flow`
- `lib/formats/email/domain_pegop.flow`
- `lib/formats/email/email_pegop.flow`
- `lib/formats/html/html2form.flow`
- `lib/formats/json/flow2json.flow`
- `lib/formats/json/json_pegop.flow`
- `lib/formats/json/ppjson.flow`
- `lib/formats/latex/latex.flow`
- `lib/formats/latex/latex_compiled_parser.flow`
- `lib/formats/latex/latex_types.flow`
- `lib/formats/lsp.flow`
- `lib/formats/php/php_ast.flow`
- `lib/formats/unicode/unidecode.flow`
- `lib/formats/uri/uri_pegop.flow`
- `lib/formats/uri2/uri2_ast.flow`
- `lib/formats/uri2/uri2_parser.flow`
- `lib/formats/wabt.flow`
- `lib/formats/webvtt/webvtt_pegop.flow`
- `lib/formats/webvtt/webvtt_types.flow`

Read in part, only where the files above led into them, and so **not**
counted as covered — a later slice takes them whole:
`lib/lingo/compiler/syntaxtree_types.flow`, `lib/text/blueprint.flow`,
`lib/formats/dom/css.flow`, `lib/formats/dom/element.flow`,
`lib/formats/xml.flow` (covered in slice 1; its escaping helpers were read
again here and it stays covered).

### 2026-11-27 — slice 5: the rest of `lib/formats/**` on the flow side, and the Java binary and protocol decoders

This slice closes area 1 for `lib/formats/**`: what was left there is the DOM
dialect and its lowering to HTML, the typed layer of the HTML parser, the WASM
encoder and the generated URI mnemonics. Only test files remain under
`lib/formats/`. The slice then starts on the Java runtime, taking the string
and UTF-8 decoders in `Native.java`, the FastCGI protocol reader, and the file
and archive natives.

- `lib/formats/dom/assign.flow`
- `lib/formats/dom/css.flow`
- `lib/formats/dom/dom.flow`
- `lib/formats/dom/element.flow`
- `lib/formats/dom/event_handlers.flow`
- `lib/formats/dom/mathml.flow`
- `lib/formats/dom/render.flow`
- `lib/formats/dom/svg.flow`
- `lib/formats/dom/svgcss.flow`
- `lib/formats/dom/xml.flow`
- `lib/formats/dom/conversion/dom2element.flow`
- `lib/formats/dom/conversion/event_handler2elementevent.flow`
- `lib/formats/dom/conversion/svg2element.flow`
- `lib/formats/dom/conversion/svgcss2string.flow`
- `lib/formats/html/parser/html_parse_typed.flow`
- `lib/formats/html/parser/html_types.flow`
- `lib/formats/html/parser/html_types2dsl.flow`
- `lib/formats/uri2/uri2_ast_mnemonics.flow`
- `lib/formats/wasm/wasm_encode.flow`
- `lib/formats/wasm/wasm_types.flow`
- `platforms/java/com/area9innovation/flow/FastCgi.java`
- `platforms/java/com/area9innovation/flow/FastCgiMessage.java`
- `platforms/java/com/area9innovation/flow/FlowFileSystem.java`
- `platforms/java/com/area9innovation/flow/FlowHash.java`
- `platforms/java/com/area9innovation/flow/Native.java`

Read in part, only where the files above led into them, and so **not**
counted as covered — a later slice takes them whole:
`lib/tools/dsl/dsl_util.flow`, `lib/formats/dom/conversion/css2string.flow`
and `lib/formats/dom/conversion/xml2string.flow` (both covered in slice 4;
their escaping and emission were read again here and they stay covered),
`lib/formats/xml.flow` (covered in slice 1, same).

### 2026-12-04 — slice 6: area 3, the browser runtime (`platforms/js/**`)

This slice opens area 3. It takes the parts of the browser and Node runtime a
network peer or an embedded document reaches: the HTTP natives and their
response decoders, the embedded-frame widget and its cross-document bridge, the
typed-input sanitizer built on DOMPurify, the service-worker and push natives,
the WebAuthn credential natives, the WebSocket and HTTP server wrappers, the
file and clipboard natives, and `Native.hx` itself, which holds the host-call,
storage, URL-parameter, process, serialization and JSON natives.

- `platforms/js/CredentialManagement.hx`
- `platforms/js/Crypto.hx`
- `platforms/js/Database.hx`
- `platforms/js/FlowFileSystem.hx`
- `platforms/js/HistoryApi.hx`
- `platforms/js/HttpCustom.hx`
- `platforms/js/HttpServerSupport.hx`
- `platforms/js/HttpSupport.hx`
- `platforms/js/JsMd5.hx`
- `platforms/js/MathJaxClip.hx`
- `platforms/js/Native.hx`
- `platforms/js/NotificationsSupport.hx`
- `platforms/js/PdfClip.hx`
- `platforms/js/ProgressiveWebTools.hx`
- `platforms/js/PublicKeyCredentialOptions.hx`
- `platforms/js/TextInputSanitizer.hx`
- `platforms/js/Thread.hx`
- `platforms/js/Vscode.hx`
- `platforms/js/WebClip.hx`
- `platforms/js/WebRTCSupport.hx`
- `platforms/js/WebSocketServer.hx`
- `platforms/js/WebSocketServerSupport.hx`
- `platforms/js/WebSocketSupport.hx`
- `platforms/js/js/BinaryBuffer.hx`
- `platforms/js/js/BinaryParser.hx`

Named by the files above but not read, and so **not** counted as covered — a
later slice takes them whole: `www_source/sw.js` and `www/sw.min.js` (the
service worker the progressive-web natives drive), `platforms/js/Util.hx`,
`platforms/js/RenderSupport.hx` and `platforms/js/TextClip.hx` (the remaining
DOMPurify callers), `lib/math/crypto.flow`.

### 2026-12-11 — slice 7: the rest of area 3, the renderer and widget DOM surface, and the service worker

This slice closes area 3. It takes the files the earlier browser-runtime slice
named but did not read: the renderer itself and the widget classes that write to
the DOM, the Pixi monkey-patches they install, the image, video, sound and
media-capture clips, the shared request queue behind them, the font loader, and
the service worker under `www_source/`. `platforms/common/haxe/Util.hx` is the
file slice 6 recorded as `platforms/js/Util.hx`; it lives under
`platforms/common/haxe/` and is read here.

- `platforms/common/haxe/Util.hx`
- `platforms/js/AccessWidget.hx`
- `platforms/js/BluetoothSupport.hx`
- `platforms/js/DisplayObjectHelper.hx`
- `platforms/js/DropAreaClip.hx`
- `platforms/js/FlowCanvas.hx`
- `platforms/js/FlowContainer.hx`
- `platforms/js/FlowGraphics.hx`
- `platforms/js/FlowSprite.hx`
- `platforms/js/FontLoader.hx`
- `platforms/js/GeolocationSupport.hx`
- `platforms/js/HTMLStage.hx`
- `platforms/js/MediaRecorderSupport.hx`
- `platforms/js/MediaStreamSupport.hx`
- `platforms/js/NativeWidgetClip.hx`
- `platforms/js/PixiWorkarounds.hx`
- `platforms/js/Platform.hx`
- `platforms/js/RenderSupport.hx`
- `platforms/js/RenderSupportNodeJs.hx`
- `platforms/js/RequestQueue.hx`
- `platforms/js/SoundSupport.hx`
- `platforms/js/TextClip.hx`
- `platforms/js/VideoClip.hx`
- `platforms/js/nw/gui/Window.hx`
- `www_source/sw.js`

`platforms/js/nw/gui/Window.hx` holds extern declarations only and
`platforms/js/RenderSupportNodeJs.hx` is almost all stubs; both are read whole
and counted.

Named by the files above but not read, and so **not** counted as covered — a
later slice takes them whole: `www/sw.min.js` (the built copy of the service
worker read here), `platforms/js/RenderSupport3D.hx`,
`platforms/js/ThreeJSStage.hx`, `platforms/js/Object3DHelper.hx`,
`platforms/js/FlowFontStyle.hx`, `platforms/js/GesturesDetector.hx`,
`platforms/js/Mediabunny.hx`, `lib/math/crypto.flow`.

### 2026-12-18 — slice 8: area 4, the server natives and the crypto, auth and HTTP libraries

This slice opens area 4. It takes the Java natives a network peer or a database
reaches — the crypto, password and JWT hosts, the MySQL/JDBC binding, the HTTP
client and server, and the websocket client and server — together with the flow
libraries layered on them: the server entry points, the crypto and password
wrappers, the webauthn option types, the process helpers and the HTTP client
library. The Java and the flow side of each path are read together, because the
header, key and index handling is split across the two.

- `lib/crypto_aes.flow`
- `lib/jwt.flow`
- `lib/math/crypto.flow`
- `lib/net/http.flow`
- `lib/net/url.flow`
- `lib/password.flow`
- `lib/server/fastcgi.flow`
- `lib/server/http.flow`
- `lib/server/secure_context.flow`
- `lib/server/websocket.flow`
- `lib/sys/process.flow`
- `lib/webauthn/webauthn.flow`
- `lib/webauthn/webauthn_types.flow`
- `platforms/java/com/area9innovation/flow/Database.java`
- `platforms/java/com/area9innovation/flow/DownloadPermissions.java`
- `platforms/java/com/area9innovation/flow/FlowCrypto.java`
- `platforms/java/com/area9innovation/flow/FlowJwt.java`
- `platforms/java/com/area9innovation/flow/FlowPassword.java`
- `platforms/java/com/area9innovation/flow/HttpServerSupport.java`
- `platforms/java/com/area9innovation/flow/HttpSupport.java`
- `platforms/java/com/area9innovation/flow/NamedTempFiles.java`
- `platforms/java/com/area9innovation/flow/NativeHost.java`
- `platforms/java/com/area9innovation/flow/ServiceWorkerCache.java`
- `platforms/java/com/area9innovation/flow/WebSocketServerSupport.java`
- `platforms/java/com/area9innovation/flow/WebSocketSupport.java`

`ServiceWorkerCache.java` and `NativeHost.java` are stubs of a few lines and
`lib/server/secure_context.flow` is a struct declaration; all three are read
whole and counted.

Read in part, only where the files above led into them, and so **not**
counted as covered — a later slice takes them whole:
`platforms/java/com/area9innovation/flow/FlowFileSystem.java` (covered in
slice 5; its named-temp-file and download paths were read again here and it
stays covered), `platforms/js/Native.hx` (covered in slice 6, same),
`lib/net/http_types.flow`, `lib/net/url_parameter.flow`,
`lib/fs/filesystem.flow`.

### 2026-12-25 — slice 9: the rest of area 4 on the client side — `lib/net/**`, `lib/fs/**`, and the remaining server-reachable Java natives

This slice closes `lib/net/**` and `lib/fs/**`. It takes what slice 8 left in
`lib/net/`: the URL helpers that move tokens between a query and a request
header, the URL-parameter store, the URL hash and app-URL helpers, the request
record and replay helpers, the client websocket wrapper, the picture-path
helpers and the OData query builder. It then takes the whole of `lib/fs/`: the
filesystem and file-browser APIs, the local filesystem binding and the file
browser dialog. It closes with the Java natives a server path still reaches
that no earlier slice read: the per-thread callback and timer queues, the two
hash-map natives, and the Windows directory-privacy verifier with its system
directory lookup.

- `lib/fs/api_filebrowser.flow`
- `lib/fs/api_filesystem.flow`
- `lib/fs/api_localfs.flow`
- `lib/fs/filebrowser.flow`
- `lib/fs/filesystem.flow`
- `lib/net/appurl.flow`
- `lib/net/http_request_callback.flow`
- `lib/net/http_request_iscript.flow`
- `lib/net/http_request_util.flow`
- `lib/net/http_types.flow`
- `lib/net/integration_url_parameter.flow`
- `lib/net/odata.flow`
- `lib/net/picutil.flow`
- `lib/net/url.flow`
- `lib/net/url_parameter.flow`
- `lib/net/url_utils.flow`
- `lib/net/urlhash.flow`
- `lib/net/websocket.flow`
- `platforms/java/com/area9innovation/flow/BluetoothSupport.java`
- `platforms/java/com/area9innovation/flow/Callbacks.java`
- `platforms/java/com/area9innovation/flow/ConcurHashMap.java`
- `platforms/java/com/area9innovation/flow/LoadedClassesAgent.java`
- `platforms/java/com/area9innovation/flow/NativeHashMap.java`
- `platforms/java/com/area9innovation/flow/Timers.java`
- `platforms/java/com/area9innovation/flow/WindowsDirectoryPrivacy.java`
- `platforms/java/com/area9innovation/flow/WindowsSystemDirectory.java`

`lib/net/url.flow` was covered in slice 8; it is listed again because this
slice read it whole alongside `url_utils.flow` and `url_parameter.flow`, which
share its parsing. It is counted once. `BluetoothSupport.java` and
`LoadedClassesAgent.java` are stubs of a few lines, `lib/net/appurl.flow` and
`lib/net/http_request_callback.flow` are small accessor modules, and
`lib/fs/api_filesystem.flow` is an interface record; all are read whole and
counted.

Read in part, only where the files above led into them, and so **not**
counted as covered — a later slice takes them whole:
`lib/formats/html/html.flow` (covered in slice 2; its URL encoders were read
again here and it stays covered), `lib/string.flow`,
`platforms/java/com/area9innovation/flow/HttpSupport.java` and
`platforms/js/HttpSupport.hx` (both covered in slices 8 and 6, same).

### 2027-01-01 — slice 10: the rest of area 4 — the Haxe-side natives and the remaining Java hosts — and the core headers added since slice 3

This slice closes the Node-side and Java parts of area 4. It takes the host
classes the server natives bind to on the JavaScript targets, the shared Haxe
runtime under `platforms/common/haxe/`, and the Java hosts no earlier slice
read: the media natives, the renderer and sound stubs, and the field-type,
struct and reference classes. It closes with the three headers that were added
to `platforms/common/cpp/core/` after slice 3 read that folder.

- `platforms/common/cpp/core/JitMetadata.h`
- `platforms/common/cpp/core/ReplaceFile.h`
- `platforms/common/cpp/core/ScopedFd.h`
- `platforms/common/haxe/Errors.hx`
- `platforms/common/haxe/FlowArray.hx`
- `platforms/common/haxe/FlowUtil.hx`
- `platforms/common/haxe/HaxeRuntime.hx`
- `platforms/common/haxe/Md5.hx`
- `platforms/common/haxe/NativeTime.hx`
- `platforms/java/com/area9innovation/flow/FieldType.java`
- `platforms/java/com/area9innovation/flow/Mediabunny.java`
- `platforms/java/com/area9innovation/flow/Reference.java`
- `platforms/java/com/area9innovation/flow/RenderSupport.java`
- `platforms/java/com/area9innovation/flow/RenderSupport3D.java`
- `platforms/java/com/area9innovation/flow/RuntimeType.java`
- `platforms/java/com/area9innovation/flow/SingletonStruct.java`
- `platforms/java/com/area9innovation/flow/SoundSupport.java`
- `platforms/js/DatabaseSValue.hx`
- `platforms/js/FastCgi.hx`
- `platforms/js/FlowCrypto.hx`
- `platforms/js/FlowHash.hx`
- `platforms/js/FlowJwt.hx`
- `platforms/js/FlowPassword.hx`
- `platforms/js/Memcached.hx`
- `platforms/js/Redis.hx`

`RenderSupport.java`, `RenderSupport3D.java` and `SoundSupport.java` are stubs
throughout, and of the eight files under `platforms/js/` all but
`FlowCrypto.hx` are empty or stub classes; all are read whole and counted.
`FlowUtil.hx` holds the syntax-tree helpers of the old Haxe compiler.

Read in part, only where the files above led into them, and so **not**
counted as covered — a later slice takes them whole:
`platforms/common/cpp/utils/AbstractHttpSupport.cpp`,
`lib/math/sha256.flow`, `lib/mediabunny/mediabunny.flow`, `lib/date.flow`,
`lib/utctime.flow`. Covered earlier and read again in part here:
`platforms/common/cpp/core/JitProgram.cpp` (slice 3), `lib/password.flow`
(slice 8), `platforms/java/com/area9innovation/flow/Callbacks.java` (slice 9).

## Next

241 of roughly 350 files in the listed surface are covered. Area 2 is done, and
so are the JavaScript and Java parts of area 4.

Left of areas 1 and 4 on the C++ side: `platforms/common/cpp/utils/`
(`AbstractHttpSupport.cpp`, `FileSystemInterface.cpp`, `FileLocalStore.cpp`,
`AbstractWebSocketSupport.cpp`, `flowfilestruct.cpp` and the digest helpers),
`platforms/common/cpp/gl-gui/` beyond the image loader (`GLRenderer.cpp`,
`GLFont.cpp`), and the Qt server hosts in `platforms/qt/qt-backend/`
(`CgiSupport.cpp`, `DatabaseSupport.cpp`, `HttpSupport.cpp`,
`StartProcess.cpp`, `RunParallel.cpp`).

Left over from area 3, to pick up with area 5 or in a filler slice: the 3D
renderer (`RenderSupport3D.hx`, `ThreeJSStage.hx`, `Object3DHelper.hx`,
`RenderSupport3DNodeJs.hx`, `Texture3DHelper.hx`), the media and gesture helpers
(`Mediabunny.hx`, `GesturesDetector.hx`, `CameraHx.hx`, `PDF.hx`,
`PrintingSupport.hx`, `FlowFontStyle.hx`), and the built service worker
`www/sw.min.js`.

Area 5 last: the PHP files under `www/`, the compile server and the LSP.
