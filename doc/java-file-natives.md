# Java file natives

`createTempFile(name, content)` reuses a private slot for a single basename, including after a JVM restart with the same account and temp root. Use `fileNameClient(file)` for its path: the parent is no longer the shared temp directory. Empty content leaves previous bytes intact; nonempty content replaces them. An invalid name or unavailable storage returns a file whose `fileNameClient` is `""`. Distinct names have separate directories for extracted files. Slots are not automatically deleted.

`uploadClientFile` sends the file as `binaryFile` with a fresh UUID boundary. A basename containing an ISO control character triggers `UploadError` before the request opens. For accepted names, Java follows browser `FormData` for the multipart `filename` parameter: the basename is UTF-8, `"` becomes `%22`, and backslashes and percent signs stay literal. MIME parsers may retain `%22` or treat a backslash as an escape. Receivers that decode `%22` as `"` cannot distinguish an encoded quote from a literal `%22` in the original name.

`makeFileByBlobUrl` accepts a relative or absolute destination and follows `Location` on HTTP 300, 301, 302, 303, 307 and 308, including across origins by default. Supply an application-controlled, stable directory and an owned regular file or new name. The success callback retains the supplied pathname. Downloads honor `http.maxRedirects` (default 20), disallow HTTPS downgrades, use 15 s connect and 30 s read timeouts, and check a ten-minute transfer deadline. Errors omit the request URL.

| Optional JVM property (`-Dname=value`) | Default | Meaning |
| --- | --- | --- |
| `flow.download.root` | unset | When set, restrict destinations to this absolute directory and its descendants, files directly in the verified JVM temp root, or directories inside a named slot. |
| `flow.download.origins` | unset | Comma-separated list of bare HTTP(S) origins allowed for the initial request **and each hop**. Include the port if non-default. |
| `flow.download.maxBytes` | 1073741824 | Bytes per response. |
| `flow.zip.maxEntries` | 16384 | ZIP entries, including directories. |
| `flow.zip.maxEntryBytes` | 268435456 | Expanded bytes per entry. |
| `flow.zip.maxBytes` | 1073741824 | Expanded bytes per archive. |

Downloads and `extractZipFile` publish complete files atomically. The destination filesystem must support atomic moves (hard links for new downloads in shared writable POSIX directories). ZIP limits are checked against the index before writing and against bytes during extraction. Use a caller-controlled output directory: a later error can leave earlier complete entries in place. Each operation reports one terminal callback.

New POSIX files are `0600`, and slot directories are `0700`. On Linux, replacing an owned shared data export on ext2/3/4, tmpfs, XFS or Btrfs requires system `/usr/bin/python3`: NIO cannot distinguish POSIX access ACL entries from their group mask or read the SELinux label. The completed replacement receives the verified group, mode and ACL inside a private directory. Unsupported shared POSIX policies fail without replacing the export.

On Windows, files inherit directory permissions; use private output directories for private data. Named slots require an ACL-capable filesystem and system Windows PowerShell: the JDK ACL view cannot certify a complete Windows DACL. One verifier is reused in the JVM and reads fresh descriptors; an ordinary unrestricted download does not invoke it. Custom per-file Windows export policies are not preserved by atomic replacement.
