# Java temporary files, downloads and ZIP extraction

`createTempFile(name, content)` returns a `java.io.File`. Pass a single filename, including the extension if needed, and use `fileNameClient` for its actual path. The same name selects the same slot for the same OS account and JVM temp root, including after a JVM restart. Sibling files derived from the returned path can therefore be reused as well. Nonempty content atomically replaces the slot's bytes using the Flow encoder. Null or empty content creates an empty file if absent and leaves an existing file intact. A later operation on the same name can change what an earlier handle reads; use distinct names for independent work.

The runtime reserves an account-private namespace under `java.io.tmpdir`, with a separate directory for each name. It does not adopt or remove old files directly in the shared temp root. On POSIX it verifies the owner and private directory modes and requires sticky protection for a shared writable temp root.

On Windows, named slots require persistent ACLs, system Windows PowerShell and the Windows ADSI file security API. The runtime locates PowerShell relative to the OS-mapped `ntdll.dll` and `kernel32.dll` images reported by HotSpot's local `VM.dynlibs` diagnostic. It requires a consistent system directory and a matching `SystemRoot`; an invalid hint or an unavailable diagnostic makes the verifier unavailable. It never searches `PATH` for an executable.

One verifier process serves a single preparation or download authorization. It reads the raw owner and DACL anew for each directory, in order, and identifies trustees by SID. It accepts ordinary allow/deny ACLs with a grant to the current account and a private grant inheritable by files. System and administrators may also have access; creator-owner grants must be inherit-only. An incomplete descriptor, unsupported ACE or unverifiable owner fails closed. The runtime retains no ACL results for subsequent operations.

If a valid name cannot be prepared, the synchronous native still returns a `java.io.File` with the requested basename. It does not designate a file: `exists()` is false, `toPath()` throws `InvalidPathException`, and `fileNameClient` returns `""` for both the returned handle and its `getAbsoluteFile()` form. Downloads and uploads report the failure through their error callbacks without starting a transfer.

`makeFileByBlobUrl(url, fileName, onFile, onError)` downloads a complete HTTP(S) response to the exact requested path. Supply a trusted starting origin and a destination belonging to the application. By default, the destination can be a file directly in the protected JVM temp root or inside a named slot. Only same-origin redirects are followed by default, up to five hops. For a service that redirects to a signed CDN URL on another origin, list both the service and delivery origins in `flow.download.origins`. If an application supplies an absolute path outside the JVM temp root, configure its application-controlled parent with `flow.download.root`. These restrictions also apply to precompiled callers. Java does not implement browser blob URLs.

JVM system properties for deployments with different requirements:

| Property | Default | Meaning |
| --- | --- | --- |
| `flow.download.root` | unset | Absolute path of an additional application-controlled directory for destinations. Its parent directories must be stable during use. |
| `flow.download.origins` | initial origin | Comma-separated HTTP(S) origins, including any non-default port. When set, both the first request and each redirect must match a listed origin. HTTPS cannot redirect to HTTP. |
| `flow.download.maxBytes` | 1073741824 | Maximum bytes per download. |
| `flow.zip.maxEntries` | 16384 | Maximum number of archive entries, including directories. |
| `flow.zip.maxEntryBytes` | 268435456 | Maximum expanded bytes for a single entry. |
| `flow.zip.maxBytes` | 1073741824 | Maximum expanded bytes across the archive. |

Downloads use a 15-second connection timeout, a 30-second read timeout and a ten-minute deadline checked while transferring data. Completion is reported only after the destination file is published. A failed transfer leaves an existing destination intact. Publishing a new name in a shared writable POSIX directory requires hard-link support; the operation fails rather than replacing a file concurrently created by another caller.

The download success callback receives `new File(fileName)`, retaining relative paths and directory aliases. Authorization and publication use the resolved destination. A newly created POSIX output is owner-only.

For an existing caller-owned shared data file, the Linux runtime can retain its group, read/write mode and POSIX access ACL. This applies inside `flow.download.root` as well as at other authorized destinations. On ext2/3/4, tmpfs, XFS or Btrfs, the optional system `/usr/bin/python3` inspects the two inodes' ACLs and security labels, which Java NIO does not expose fully. Sharing is applied only to the complete replacement inside a private directory, immediately before the atomic move. Failure to apply verified metadata reports an error and leaves the original in place.

Where equivalent sharing cannot be established (including a missing helper, other POSIX filesystems, multiple hard links, executable/special modes, unrecognized extended attributes or differing security labels), the POSIX replacement stays owner-only. Unlike an in-place overwrite, atomic replacement does not retain the original inode or all its metadata. For shared exports on those systems, provision the required group or access policy in the application after success and before handing the path to readers. Windows uses the destination directory's inheritance policy.

`extractZipFile` accepts an existing output directory or creates directories as needed. The caller must control the directory and keep its path stable during extraction. Once the JDK has opened the ZIP index, declared sizes and entry count are checked before output begins; streamed bytes are also bounded. Each completed file is moved into place atomically, with owner-only permissions on POSIX. A later I/O error can leave directories and earlier complete entries in place. Use a fresh directory when the entire result needs to be discarded on failure. Download and extraction destinations must support atomic moves within a directory.

`readDownloadedZip(url, read, onDone, onError)` is an optional alternative for applications that want cleanup immediately after each read. It applies the same HTTP and ZIP limits and passes the extracted directory to `read`. Read the files synchronously and return the data that should survive the call. The runtime removes this operation's fresh directory before invoking `onDone(result)` or `onError(message)`, including on allocation, download, extraction or reader failure. A filesystem error preventing cleanup is reported as an error. Existing callers can continue using the named file and extraction natives without migrating to this API.
