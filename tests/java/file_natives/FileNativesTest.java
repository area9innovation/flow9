import com.area9innovation.flow.FlowFileSystem;
import com.area9innovation.flow.Native;
import com.sun.net.httpserver.HttpServer;
import java.io.File;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.Arrays;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

// Run in a fresh JVM with java.io.tmpdir set to an empty test directory.
public class FileNativesTest {
	private static void check(boolean condition, String message) {
		if (!condition) throw new AssertionError(message);
	}

	private static void checkTempFiles() throws Exception {
		String content = "report \u03c0 \ud83c\udf0d";
		File first = FlowFileSystem.createTempFile("report.txt", content);
		Path path = Path.of(FlowFileSystem.fileName(first));
		check(first.getName().equals("report.txt") && FlowFileSystem.fileType(first).equals("txt"), "filename and extension");
		for (String empty : new String[]{null, "", new String(new char[0])}) {
			File other = FlowFileSystem.createTempFile("report.txt", empty);
			check(!first.getParent().equals(other.getParent()) && Files.size(other.toPath()) == 0, "independent empty file");
		}
		check(Files.readString(path).equals(content), "first file preserved");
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
	}

	public static void main(String[] args) throws Exception {
		Path root = Path.of(System.getProperty("java.io.tmpdir")).toRealPath();
		try (var files = Files.list(root)) { check(files.findAny().isEmpty(), "use an empty java.io.tmpdir"); }
		checkTempFiles();
		checkDownloads(root);
		checkArchives(root);
		System.out.println("Java file native checks passed");
	}
}
