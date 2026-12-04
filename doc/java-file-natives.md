# Java temporary files, downloads and ZIP extraction

`createTempFile(name, content)` returns a `java.io.File` in a fresh, private directory in the JVM's temporary workspace. Pass a single filename, including the extension if needed. `fileNameClient` returns the actual path. Two calls with the same name yield independent files. The caller owns this allocation until its last use. Older Java runtimes returned files directly in the shared temporary directory: never assume that an arbitrary file's parent belongs to the caller. For a temporary archive, use `readDownloadedZip` to handle allocation and release as one operation. An I/O error in synchronous `createTempFile` raises an exception because it has no error callback.

`makeFileByBlobUrl(url, fileName, onFile, onError)` downloads a complete HTTP(S) response to the exact requested path. Supply a trusted starting origin and a destination belonging to the application. By default, the destination can be a file directly in `java.io.tmpdir` or inside the private workspace used by `createTempFile`. Only redirects within the original origin are followed, up to five hops. Java does not implement browser blob URLs.

JVM system properties for deployments with different requirements:

| Property | Default | Meaning |
| --- | --- | --- |
| `flow.download.root` | unset | Absolute path of an additional application-controlled directory for destinations. Its parent directories must be stable during use. |
| `flow.download.origins` | initial origin | Comma-separated HTTP(S) origins, including any non-default port. When set, both the first request and each redirect must match a listed origin. HTTPS cannot redirect to HTTP. |
| `flow.download.maxBytes` | 1073741824 | Maximum bytes per download. |
| `flow.zip.maxEntries` | 16384 | Maximum number of archive entries, including directories. |
| `flow.zip.maxEntryBytes` | 268435456 | Maximum expanded bytes for a single entry. |
| `flow.zip.maxBytes` | 1073741824 | Maximum expanded bytes across the archive. |

Downloads use a 15-second connection timeout, a 30-second read timeout and a ten-minute deadline checked while transferring data. Completion is reported only after the destination file is published. A failed transfer leaves an existing destination intact.

`extractZipFile` accepts an existing output directory or creates directories as needed. The caller must control the directory and keep its path stable during extraction. Once the JDK has opened the ZIP index, declared sizes and entry count are checked before output begins; streamed bytes are also bounded. Each completed file is moved into place atomically, with owner-only permissions on POSIX. A later I/O error can leave directories and earlier complete entries in place. Use a fresh directory when the entire result needs to be discarded on failure. Download and extraction destinations must support atomic moves within a directory.

`readDownloadedZip(url, read, onDone, onError)` owns the temporary archive and its extracted files. It applies the same HTTP and ZIP limits and passes the extracted directory to `read`. Read the files synchronously and return the data that should survive the call. The runtime removes this operation's fresh directory before invoking `onDone(result)` or `onError(message)`, including on allocation, download, extraction or reader failure. A filesystem error preventing cleanup is reported as an error. Use `createTempFile` and `extractZipFile` instead when the files themselves must outlive the callback.
