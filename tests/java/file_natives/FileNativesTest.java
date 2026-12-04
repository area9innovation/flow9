import com.area9innovation.flow.FlowFileSystem;
import com.area9innovation.flow.FlowRuntime;
import com.area9innovation.flow.HttpSupport;
import com.area9innovation.flow.Native;
import com.sun.net.httpserver.HttpServer;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileNotFoundException;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.InvalidPathException;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFileAttributes;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.Arrays;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

// Run in a fresh JVM with java.io.tmpdir set to an empty test directory.
public class FileNativesTest {
	private static void check(boolean condition, String message) {
		if (!condition) throw new AssertionError(message);
	}

	private static void checkTempFiles() throws Exception {
		Path root = Path.of(System.getProperty("java.io.tmpdir")).toRealPath();
		Path unrelated = Files.writeString(root.resolve("report.txt"), "original");
		String content = "report \u03c0 \ud83c\udf0d";
		File first = FlowFileSystem.createTempFile("report.txt", content);
		Path path = Path.of(FlowFileSystem.fileName(first));
		check(first.getName().equals("report.txt") && FlowFileSystem.fileType(first).equals("txt"), "filename and extension");
		int index = 0;
		for (String empty : new String[]{null, "", new String(new char[0])}) {
			File other = FlowFileSystem.createTempFile("empty-" + index++ + ".txt", empty);
			check(!first.getParent().equals(other.getParent()) && Files.size(other.toPath()) == 0, "new empty named file");
			check(FlowFileSystem.createTempFile("report.txt", empty).equals(first), "prepare existing name");
			check(Files.readString(path).equals(content), "empty preparation preserves bytes");
		}
		check(FlowFileSystem.createTempFile("report.txt", "replacement").equals(first), "replace at same path");
		runChild(root, "reuse", path.toString());
		check(Files.readString(path).equals("from second JVM"), "earlier handle still names the slot");
		check(Files.readString(unrelated).equals("original"), "unrelated shared-temp name preserved");
		runChild(unrelated, "unavailable", "");  // A non-directory temp setting cannot allocate files.
		runChild(root.resolve("missing-storage"), "unavailable", "");
		// A serialized integer can contain a standalone UTF-16 code unit.
		String serialized = Native.toBinary(0xd800);
		Path packed = FlowFileSystem.createTempFile("number.bin", serialized).toPath();
		check(Arrays.equals(Files.readAllBytes(packed), Native.string2utf8Bytes(serialized)), "serialized Flow content");
		if (path.getFileSystem().supportedFileAttributeViews().contains("posix")) {
			check(Files.getPosixFilePermissions(path).equals(PosixFilePermissions.fromString("rw-------")), "file mode");
			check(Files.getPosixFilePermissions(path.getParent()).equals(PosixFilePermissions.fromString("rwx------")), "directory mode");
		}
		try {
			FlowFileSystem.createTempFile("notes/report.txt", content);
			throw new AssertionError("expected a leaf filename");
		} catch (IllegalArgumentException expected) {
		}
	}

	private static void runChild(Path tmp, String mode, String path) throws Exception {
		Process child = new ProcessBuilder(Path.of(System.getProperty("java.home"), "bin", "java").toString(),
			"-Djava.io.tmpdir=" + tmp, "-cp", System.getProperty("java.class.path"), "FileNativesTest", mode, path)
			.inheritIO().start();
		check(child.waitFor() == 0, mode + " in a fresh JVM");
	}

	private static void download(String url, Path target, boolean success) {
		AtomicInteger done = new AtomicInteger(), errors = new AtomicInteger();
		FlowFileSystem.makeFileByBlobUrl(url, target.toString(), file -> {
			check(((File)file).toPath().equals(target), "returned destination");
			done.incrementAndGet();
			return null;
		}, message -> {
			check(!message.isEmpty() && !message.contains(url), "download diagnostic");
			errors.incrementAndGet();
			return null;
		});
		check(done.get() == (success ? 1 : 0) && errors.get() == (success ? 0 : 1), "download callbacks");
	}

	private static void checkExplicitDestinations(Path root, Path appDir, String url, byte[] data) throws Exception {
		Path file = appDir.resolve("shared.bin");
		Path cwd = Path.of("").toAbsolutePath();
		// The JVM temp directory can be on a different Windows drive from the checkout.
		Path supplied = cwd.getRoot().equals(file.getRoot()) ? cwd.relativize(file) : file;
		download(url, supplied, true);
		check(Arrays.equals(data, Files.readAllBytes(file)), "supplied relative destination");
		if (!file.getFileSystem().supportedFileAttributeViews().contains("posix")) return;
		check(Files.getPosixFilePermissions(file).equals(PosixFilePermissions.fromString("rw-------")), "new explicit download stays private");
		Path alias = Files.createSymbolicLink(root.resolve("export-alias"), appDir);
		System.setProperty("flow.download.root", alias.toString());
		Path aliased = alias.resolve(file.getFileName());
		download(url, aliased, true);
		check(Files.isSameFile(aliased, file), "alias selects the authorized file");
		if ("Linux".equals(System.getProperty("os.name")) && Files.isExecutable(Path.of("/usr/bin/python3")) &&
				Set.of("ext4", "tmpfs").contains(Files.getFileStore(file).type())) {
			var group = Files.readAttributes(file, PosixFileAttributes.class).group();
			var permissions = PosixFilePermissions.fromString("rw-r-----");
			Files.setPosixFilePermissions(file, permissions);
			Files.writeString(file, "previous");
			System.setProperty("flow.download.maxBytes", "4");
			download(url, aliased, false);
			check(Files.readString(file).equals("previous") && Files.getPosixFilePermissions(file).equals(permissions), "failed download preserved access and bytes");
			System.clearProperty("flow.download.maxBytes");
			download(url, aliased, true);
			var updated = Files.readAttributes(file, PosixFileAttributes.class);
			check(Arrays.equals(data, Files.readAllBytes(file)) && updated.permissions().equals(permissions) && updated.group().equals(group), "group-readable replacement");
			for (String mode : new String[]{"-w-r-----", "-w-rw----", "r--r-----"}) {
				checkPublisherAccess(appDir.resolve(mode + ".bin"), url, data, mode, false);
			}
			if (Files.isExecutable(Path.of("/usr/bin/setfacl")) && Files.isExecutable(Path.of("/usr/bin/getfacl"))) {
				checkPublisherAccess(appDir.resolve("with-acl.bin"), url, data, "-w-r-----", true);
			}
		}
	}

	private static String aclCommand(String... command) throws Exception {
		Process process = new ProcessBuilder(command).redirectErrorStream(true).start();
		String output = new String(process.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
		check(process.waitFor() == 0, "ACL fixture: " + output);
		return output;
	}

	private static void checkPublisherAccess(Path file, String url, byte[] data, String mode, boolean namedAcl) throws Exception {
		byte[] previous = "previous export".getBytes(StandardCharsets.UTF_8);
		Files.write(file, previous);
		var group = Files.readAttributes(file, PosixFileAttributes.class).group();
		var permissions = PosixFilePermissions.fromString(mode);
		try (var original = Files.newInputStream(file)) {
			if (namedAcl) {
				Object gid = Files.getAttribute(file, "unix:gid");
				aclCommand("/usr/bin/setfacl", "-m", "g::---,g:" + gid + ":r--", "--", file.toString());
			}
			Files.setPosixFilePermissions(file, permissions);
			String[] readAcl = {"/usr/bin/getfacl", "-acEnp", "--", file.toString()};
			String acl = namedAcl ? aclCommand(readAcl) : "";
			download(url, file, true);
			var updated = Files.readAttributes(file, PosixFileAttributes.class);
			check(updated.permissions().equals(permissions) && updated.group().equals(group), "publisher access: " + mode);
			if (namedAcl) check(aclCommand(readAcl).equals(acl), "named-group ACL preserved");
			check(Arrays.equals(original.readAllBytes(), previous), "old inode not truncated or rewritten");
		}
		// Verify the new bytes only after checking the publisher's original access policy.
		Files.setPosixFilePermissions(file, PosixFilePermissions.fromString("rw-------"));
		check(Arrays.equals(Files.readAllBytes(file), data), "complete published bytes: " + mode);
	}

	private static void checkDownloads(Path root) throws Exception {
		byte[] data = new byte[]{0, 1, 2, 3, -1};
		HttpServer server = HttpServer.create(new InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0), 0);
		server.createContext("/data", exchange -> {
			exchange.sendResponseHeaders(200, 0); // Chunked: no advance length hint.
			try (OutputStream out = exchange.getResponseBody()) { out.write(data); }
		});
		server.createContext("/next", exchange -> {
			exchange.getResponseHeaders().set("Location", "/data");
			exchange.sendResponseHeaders(302, -1);
			exchange.close();
		});
		AtomicReference<String> uploaded = new AtomicReference<>();
		server.createContext("/upload", exchange -> {
			uploaded.set(new String(exchange.getRequestBody().readAllBytes(), StandardCharsets.ISO_8859_1));
			exchange.sendResponseHeaders(200, 2);
			try (OutputStream out = exchange.getResponseBody()) { out.write(new byte[]{'o', 'k'}); }
		});
		HttpServer mirror = HttpServer.create(new InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0), 0);
		String mirrorOrigin = "http://127.0.0.1:" + mirror.getAddress().getPort();
		AtomicInteger mirrorRequests = new AtomicInteger();
		mirror.createContext("/data", exchange -> {
			mirrorRequests.incrementAndGet();
			exchange.sendResponseHeaders(200, data.length);
			try (OutputStream out = exchange.getResponseBody()) { out.write(data); }
		});
		server.createContext("/mirror", exchange -> {
			exchange.getResponseHeaders().set("Location", mirrorOrigin + "/data");
			exchange.sendResponseHeaders(302, -1);
			exchange.close();
		});
		mirror.start();
		server.start();
		String origin = "http://127.0.0.1:" + server.getAddress().getPort();
		try {
			Path target = FlowFileSystem.createTempFile("asset.bin", "placeholder").toPath();
			System.setProperty("flow.download.maxBytes", "5");
			download(origin + "/next", target, true);
			check(Arrays.equals(data, Files.readAllBytes(target)), "chunked response and same-origin redirect");
			AtomicInteger successes = new AtomicInteger();
			HttpSupport.uploadNativeFile(target.toFile().getAbsoluteFile(), origin + "/upload", new Object[0], new Object[0],
				() -> null, value -> { check(value.equals("ok\n"), "upload reply"); successes.incrementAndGet(); return null; },
				message -> { throw new AssertionError(message); }, (sent, total) -> null);
			long deadline = System.nanoTime() + java.util.concurrent.TimeUnit.SECONDS.toNanos(10);
			while (!FlowRuntime.getCallbacks().isEmpty() && System.nanoTime() < deadline) {
				FlowRuntime.getCallbacks().execute();
				Thread.sleep(1);
			}
			check(successes.get() == 1 && FlowRuntime.getCallbacks().isEmpty(), "one upload completion");
			check(uploaded.get().contains("filename=\"asset.bin\"") && uploaded.get().contains(new String(data, StandardCharsets.ISO_8859_1)), "uploaded basename and bytes");
			Path direct = root.resolve("media.bin");
			download(origin + "/data", direct, true);
			check(Arrays.equals(data, Files.readAllBytes(direct)), "direct temp destination");
			System.setProperty("flow.download.maxBytes", "4");
			Files.writeString(target, "keep");
			download(origin + "/data", target, false);
			check(Files.readString(target).equals("keep"), "partial download not published");
			try (var files = Files.list(target.getParent())) { check(files.count() == 1, "download staging cleaned"); }
			System.clearProperty("flow.download.maxBytes");
			Path appDir = Files.createDirectory(root.resolve("exports"));
			Path export = appDir.resolve("asset.bin");
			download(origin + "/data", export, false);
			System.setProperty("flow.download.root", appDir.toString());
			System.setProperty("flow.download.origins", origin);
			checkExplicitDestinations(root, appDir, origin + "/data", data);
			download(origin + "/data", export, true);
			download(origin + "/mirror", export, false);
			check(mirrorRequests.get() == 0, "redirect checked before request");
			System.setProperty("flow.download.origins", origin + "," + mirrorOrigin);
			download(origin + "/mirror", export, true);
			check(mirrorRequests.get() == 1, "configured second origin");
			System.setProperty("flow.download.origins", "https://example.invalid");
			download(origin + "/data", export, false);
		} finally {
			server.stop(0);
			mirror.stop(0);
		}
	}

	private static void checkConfiguredDownload(Path output) throws Exception {
		HttpServer server = HttpServer.create(new InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0), 0);
		server.createContext("/files/", exchange -> {
			String resource = exchange.getRequestURI().toString();
			if (resource.equals("/files/report?initial=1")) {
				exchange.getResponseHeaders().set("Location", "?download=1");
				exchange.sendResponseHeaders(307, -1);
			} else {
				byte[] data = (resource.equals("/files/report?download=1") ? "report" : "index").getBytes(StandardCharsets.UTF_8);
				exchange.sendResponseHeaders(200, data.length);
				try (OutputStream out = exchange.getResponseBody()) { out.write(data); }
			}
			exchange.close();
		});
		server.start();
		try {
			System.setProperty("flow.download.root", output.toString());
			Path target = output.resolve("report.txt");
			download("http://127.0.0.1:" + server.getAddress().getPort() + "/files/report?initial=1", target, true);
			check(Files.readString(target).equals("report"), "query-only redirect retains the path");
		} finally {
			System.clearProperty("flow.download.root");
			server.stop(0);
		}
	}

	private static void extract(Path archive, Path target, boolean success) {
		AtomicInteger done = new AtomicInteger(), errors = new AtomicInteger();
		FlowFileSystem.extractZipFile(archive.toString(), target.toString(), () -> {
			done.incrementAndGet();
			return null;
		}, message -> {
			check(!message.isEmpty(), "archive diagnostic");
			errors.incrementAndGet();
			return null;
		});
		check(done.get() == (success ? 1 : 0) && errors.get() == (success ? 0 : 1), "archive callbacks");
	}

	private static void checkArchives(Path root) throws Exception {
		Path archive = root.resolve("sample.zip");
		String[] names = {"notes/", "notes/one.txt", "notes/two.txt"};
		String[] contents = {"", "one", "two"};
		try (ZipOutputStream zip = new ZipOutputStream(Files.newOutputStream(archive))) {
			for (int i = 0; i < names.length; ++i) {
				zip.putNextEntry(new ZipEntry(names[i]));
				zip.write(contents[i].getBytes(StandardCharsets.UTF_8));
				zip.closeEntry();
			}
		}
		Path out = root.resolve("out");
		for (String[] limit : new String[][]{{"flow.zip.maxEntries", "2"}, {"flow.zip.maxEntryBytes", "2"}, {"flow.zip.maxBytes", "5"}}) {
			System.setProperty(limit[0], limit[1]);
			extract(archive, out, false);
			check(Files.notExists(out), "quota checked before output: " + limit[0]);
			System.clearProperty(limit[0]);
		}
		System.setProperty("flow.zip.maxEntries", "3");
		System.setProperty("flow.zip.maxEntryBytes", "3");
		System.setProperty("flow.zip.maxBytes", "6");
		Files.createDirectories(out.resolve(names[2])); // An ordinary output conflict on the last entry.
		extract(archive, out, false);
		check(Files.readString(out.resolve(names[1])).equals("one"), "earlier complete entry available");
		Files.delete(out.resolve(names[2]));
		Files.writeString(out.resolve(names[1]), "old content");
		extract(archive, out, true);
		check(Files.readString(out.resolve(names[1])).equals("one"), "replacement on retry");
		check(Files.readString(out.resolve(names[2])).equals("two"), "successful extraction at all limits");
		extract(root.resolve("missing.zip"), out, false);
		checkScopedRead(archive);
	}

	private static void checkScopedRead(Path archive) throws Exception {
		System.clearProperty("flow.download.origins");
		HttpServer server = HttpServer.create(new InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0), 0);
		server.createContext("/notes", exchange -> {
			exchange.sendResponseHeaders(200, Files.size(archive));
			try (OutputStream out = exchange.getResponseBody()) { Files.copy(archive, out); }
		});
		server.start();
		String url = "http://127.0.0.1:" + server.getAddress().getPort() + "/notes";
		try {
			for (boolean fail : new boolean[]{false, true}) {
				AtomicReference<Path> scope = new AtomicReference<>();
				AtomicInteger terminal = new AtomicInteger();
				FlowFileSystem.readDownloadedZip(url, directory -> {
					Path contents = Path.of(directory);
					scope.set(contents.getParent());
					if (fail) throw new IllegalStateException("reader unavailable");
					return Native.getFileContent(contents.resolve("notes/one.txt").toString());
				}, value -> {
					check(!fail && value.equals("one") && Files.notExists(scope.get()), "released before success");
					terminal.incrementAndGet();
					return null;
				}, error -> {
					check(fail && scope.get() != null && Files.notExists(scope.get()), "released before error");
					terminal.incrementAndGet();
					return null;
				});
				check(terminal.get() == 1 && Files.exists(archive), "scoped read leaves the original archive intact");
			}
		} finally {
			server.stop(0);
		}
	}

	public static void main(String[] args) throws Exception {
		if (args.length == 2 && args[0].equals("reuse")) {
			File file = FlowFileSystem.createTempFile("report.txt", null);
			check(file.getAbsolutePath().equals(args[1]) && Files.readString(file.toPath()).equals("replacement"), "persistent named slot");
			check(FlowFileSystem.createTempFile("report.txt", "from second JVM").equals(file), "update after restart");
			return;
		}
		if (args.length == 2 && args[0].equals("unavailable")) {
			File file = FlowFileSystem.createTempFile("report.txt", "");
			check(file.getName().equals("report.txt") && !file.exists() && !file.getAbsoluteFile().exists(), "unavailable File and basename");
			check(FlowFileSystem.fileName(file).isEmpty() && FlowFileSystem.fileType(file).equals("txt") &&
				FlowFileSystem.fileSizeNative(file) == 0 && FlowFileSystem.fileModifiedNative(file) == 0, "unavailable file metadata");
			try (FileInputStream in = new FileInputStream(file)) {
				throw new AssertionError("an unavailable file must not open");
			} catch (FileNotFoundException expected) {
			}
			try {
				file.toPath();
				throw new AssertionError("an unavailable file must not resolve to a filesystem path");
			} catch (InvalidPathException expected) {
			}
			for (File upload : new File[]{file, file.getAbsoluteFile()}) {
				String path = FlowFileSystem.fileName(upload);
				check(path.isEmpty(), "unavailable filename, including absolute File");
				AtomicInteger errors = new AtomicInteger();
				FlowFileSystem.makeFileByBlobUrl("unused", path, f -> { throw new AssertionError("unexpected file"); },
					message -> { check(message.contains("destination"), "destination error"); errors.incrementAndGet(); return null; });
				check(errors.get() == 1, "failed allocation reaches error callback");
				AtomicInteger uploadErrors = new AtomicInteger();
				HttpSupport.uploadNativeFile(upload, "unused", new Object[0], new Object[0],
					() -> { throw new AssertionError("unexpected upload"); }, value -> { throw new AssertionError("unexpected data"); },
					message -> { uploadErrors.incrementAndGet(); return null; }, (sent, total) -> { throw new AssertionError("unexpected progress"); });
				FlowRuntime.getCallbacks().execute();
				check(uploadErrors.get() == 1 && FlowRuntime.getCallbacks().isEmpty(), "unavailable upload reports one error");
			}
			return;
		}
		// An explicit destination can also be tested with an unavailable JVM temp directory.
		if (args.length == 1) {
			checkConfiguredDownload(Path.of(args[0]).toRealPath());
			return;
		}
		Path root = Path.of(System.getProperty("java.io.tmpdir")).toRealPath();
		try (var files = Files.list(root)) { check(files.findAny().isEmpty(), "use an empty java.io.tmpdir"); }
		checkConfiguredDownload(Files.createDirectory(root.resolve("configured")));
		try (var files = Files.list(root)) { check(files.count() == 1, "download authorization created no temp workspace"); }
		checkTempFiles();
		checkDownloads(root);
		checkArchives(root);
		System.out.println("Java file native checks passed");
	}
}
