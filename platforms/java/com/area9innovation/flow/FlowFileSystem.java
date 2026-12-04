package com.area9innovation.flow;

import java.util.*;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import java.io.ByteArrayInputStream;
import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.*;
import java.nio.file.*;
import java.nio.file.attribute.BasicFileAttributes;
import java.nio.file.attribute.PosixFilePermissions;
import java.nio.channels.Channels;
import java.util.concurrent.TimeUnit;

public class FlowFileSystem extends NativeHost {
	public static String createDirectory(String path) {
		try {
			File file = new File(path);
			if (file.mkdirs()) {
				return "";
			} else {
				return "Could not make " + path;
			}
		} catch (SecurityException se) {
			return "Security exception when making " + path;
		}
	}
	public static String deleteDirectory(String path) {
		File file = new File(path);
		if (file.delete()) {
			return "";
		} else {
			return "Could not delete " + path;
		}
	}
	public static String deleteFile(String path) {
		File file = new File(path);
		if (file.delete()) {
			return "";
		} else {
			return "Could not delete " + path;
		}
	}
	public static String renameFile(String old, String newname) {
		File file = new File(old);
		File newfile = new File(newname);
		if (file.renameTo(newfile)) {
			return "";
		} else {
			return "Could not rename " + old + " to " + newname;
		}
	}
	public static boolean fileExists(String path) {
		File file = new File(path);
		return file.exists();
	}
	public static boolean canCopyLocal(String src, String folder, String dest) {
		try {
			Path source = Paths.get(src), target = Paths.get(dest);
			if (!Files.notExists(target) && Files.isSameFile(source, target)) return false;
			if (Files.isDirectory(source)) {
				for (Path p = Paths.get(folder).toRealPath(); p != null; p = p.getParent())
					if (Files.isSameFile(source, p)) return false;
			}
			return true;
		} catch (IOException | InvalidPathException | SecurityException ex) {
			return false;
		}
	}
	public static boolean isDirectory(String path) {
		File file = new File(path);
		return file.isDirectory();
	}
	public static boolean isLocalCopyFile(String path) {
		try {
			return Files.isRegularFile(Paths.get(path));
		} catch (InvalidPathException | SecurityException ex) {
			return false;
		}
	}
	public static Struct listLocalCopyDirectory(String path) {
		try {
			Path dir = Paths.get(path);
			BasicFileAttributes attrs = Files.readAttributes(dir, BasicFileAttributes.class, LinkOption.NOFOLLOW_LINKS);
			if (attrs.isDirectory() && !attrs.isOther()) {
				List<String> names = new ArrayList<>();
				try (DirectoryStream<Path> children = Files.newDirectoryStream(dir)) {
					for (Path child : children) names.add(child.getFileName().toString());
				}
				return FlowRuntime.makeStructValueUnchecked("Some", new Object[]{names.toArray()}, null);
			}
		} catch (IOException | DirectoryIteratorException | InvalidPathException | SecurityException ex) {
			// A failed listing must not look like an empty directory.
		}
		return FlowRuntime.makeStructValueUnchecked("None", new Object[0], null);
	}
	public static Object[] readDirectory(String path) {
		File file = new File(path);
		String[] fileNames = file.list();
		if (fileNames == null) {
			return new Object[0];
		} else {
			return fileNames;
		}
	}
	public static double fileSize(String path) {
		File file = new File(path);
		return file.length();
	}
	public static double fileModified(String path) {
		File file = new File(path);
		double d = file.lastModified() / 1000;
		return Math.round(d) * 1000;
	}
	public static double fileModifiedPrecise(String path) {
		File file = new File(path);
		return file.lastModified();
	}

	public static String resolveRelativePath(String path) {
		File file = new File(path);
		try {
			path = file.getCanonicalPath();
			if (File.separator.equals("\\")) {
				path = path.replace('\\', '/');
			}
			return path;
		} catch (Exception e) {
			return "";
		}
	}

    public static Object openFileDialog(Integer maxFiles, Object[] fileTypes, Func1<Object, Object[]> callback) {
		return null;
    }

    public static String fileName(Object file) {
		try {
			String path = ((File)file).getAbsolutePath();
			Paths.get(path); // An absolute File derived from an unavailable handle is no longer its subclass.
			return path;
		} catch (InvalidPathException e) {
			return "";
		}
    }

    public static Object readFile(Object file, String as, Func1<Object,String> onData, Func1<Object, String> onError) {
		return null;
    }

    public static Object readFileEnc(Object file, String as, String enc, Func1<Object,String> onData, Func1<Object, String> onError) {
		return null;
    }

	public static Object getFileByPath(String path) {
		return new File(path);
	}

	public static String fileType(Object file) {
		File _file = (File)file;
		String _fileName = _file.getName();

		int index = _fileName.lastIndexOf('.');
	    if (index > 0) {
			return _fileName.substring(index + 1);
	    } else {
	    	return "";
	    }
	}
	public static double fileSizeNative(Object file) {
		File _file = (File)file;
		return (double)_file.length();
	}
	public static double fileModifiedNative(Object file) {
		File _file = (File)file;
		double d = _file.lastModified() / 1000;
		return Math.round(d) * 1000;
	}
	public static Object makeFileByBlobUrl(String url, String fileName, Func1<Object,Object> onFile, Func1<Object,String> onError) {
		try {
			if (fileName.isEmpty()) throw new FileConstraintException("No download destination available");
			Path requested = Paths.get(fileName).toAbsolutePath();
			if (requested.getParent() == null) throw new FileConstraintException("Expected a file name");
			Path parent = requested.getParent().toRealPath();
			Path target = parent.resolve(requested.getFileName()).normalize();
			if (!parent.equals(target.getParent())) {
				throw new FileConstraintException("Expected a temporary destination");
			}
			if (!isDownloadDirectory(parent)) {
				throw new FileConstraintException("Destination is outside the download directory");
			}
			Publication publication = Publication.REPLACE;
			if (NamedTempFiles.checkFileIfPresent(target)) {
				if (DownloadPermissions.hasSharedMode(target)) publication = Publication.PRESERVE_ACCESS;
			} else if (NamedTempFiles.isSharedDirectory(parent)) {
				publication = Publication.CREATE_NEW;
			}
			download(new URI(url), target, publication);
		} catch (IOException | URISyntaxException | IllegalArgumentException | SecurityException | UnsupportedOperationException e) {
			onError.invoke("Could not download the file: " + fileError(e));
			return null;
		}
		onFile.invoke(new File(fileName));
		return null;
	}

	private static String fileError(Exception e) {
		// URL exceptions can include the full request URI, including its query string.
		return e instanceof FileConstraintException ? e.getMessage() : e.getClass().getSimpleName();
	}

	private static boolean isDownloadDirectory(Path parent) throws IOException {
		String root = System.getProperty("flow.download.root");
		if (root != null) {
			Path configured = Paths.get(root);
			if (configured.isAbsolute() && Files.isDirectory(configured) && parent.startsWith(configured.toRealPath())) return true;
		}
		Path tempRoot = Paths.get(System.getProperty("java.io.tmpdir")).toRealPath();
		return NamedTempFiles.allowsDownload(tempRoot, parent);
	}

	private static URI httpOrigin(URI uri) throws IOException, URISyntaxException {
		String scheme = uri.getScheme();
		boolean https = "https".equalsIgnoreCase(scheme);
		if ((!https && !"http".equalsIgnoreCase(scheme)) || uri.getHost() == null || uri.getUserInfo() != null) {
			throw new FileConstraintException("Expected an HTTP or HTTPS origin");
		}
		int defaultPort = https ? 443 : 80;
		int port = uri.getPort() == defaultPort ? -1 : uri.getPort();
		return new URI(scheme, null, uri.getHost(), port, null, null, null);
	}

	private static Set<URI> downloadOrigins(URI uri) throws IOException, URISyntaxException {
		Set<URI> allowed = new HashSet<>();
		String origins = System.getProperty("flow.download.origins");
		if (origins == null) {
			allowed.add(httpOrigin(uri));
		} else {
			for (String value : origins.split(",")) {
				URI configured = new URI(value.trim());
				URI origin = httpOrigin(configured);
				String path = configured.getRawPath();
				if ((!path.isEmpty() && !path.equals("/")) || configured.getRawQuery() != null || configured.getRawFragment() != null) {
					throw new FileConstraintException("Expected a bare origin in flow.download.origins");
				}
				allowed.add(origin);
			}
		}
		return allowed;
	}

	private static void download(URI uri, Path target, Publication publication) throws IOException, URISyntaxException {
		Set<URI> allowed = downloadOrigins(uri);
		long limit = fileLimit("flow.download.maxBytes", 1L << 30);
		long deadline = System.nanoTime() + TimeUnit.MINUTES.toNanos(10);
		for (int redirects = 0; redirects <= 5; redirects++) {
			if (!allowed.contains(httpOrigin(uri))) throw new FileConstraintException("Unexpected download origin");
			HttpURLConnection connection = (HttpURLConnection)uri.toURL().openConnection();
			try {
				connection.setInstanceFollowRedirects(false);
				connection.setConnectTimeout(15000);
				connection.setReadTimeout(30000);
				int status = connection.getResponseCode();
				if (status == 301 || status == 302 || status == 303 || status == 307 || status == 308) {
					String location = connection.getHeaderField("Location");
					if (location == null) throw new FileConstraintException("Missing redirect location");
					// URI.resolve drops the last path segment for a query-only reference.
					URI next = location.startsWith("?")
						? new URI(uri.getScheme() + "://" + uri.getRawAuthority() + uri.getRawPath() + location)
						: uri.resolve(location);
					if ("https".equalsIgnoreCase(uri.getScheme()) && !"https".equalsIgnoreCase(next.getScheme())) {
						throw new FileConstraintException("Expected HTTPS redirect");
					}
					uri = next;
					continue;
				}
				if (status < 200 || status >= 300 || status == 206) throw new FileConstraintException("Unexpected HTTP status: " + status);
				writeCompleteFile(target, connection::getInputStream, connection.getContentLengthLong(), limit, new byte[32768], deadline, publication);
				return;
			} finally {
				connection.disconnect();
			}
		}
		throw new FileConstraintException("Too many download redirects");
	}

	// Retain the File signature and basename, but never resolve a failed allocation to a real path.
	static final class UnavailableTempFile extends File {
		private static final long serialVersionUID = 1L;
		private UnavailableTempFile(String name) {
			super("\0" + File.separator + name);
		}
	}

	public static File createTempFile(String name, String content) {
		Path leaf = Paths.get(name);
		if (leaf.getRoot() != null || leaf.getNameCount() != 1 || name.isEmpty() || name.equals(".") || name.equals("..")
				|| name.indexOf('/') >= 0 || name.indexOf('\\') >= 0) {
			throw new IllegalArgumentException("Expected a temporary file name");
		}
		try {
			Path file = NamedTempFiles.slot(name);
			if (content == null || content.isEmpty()) {
				try (OutputStream out = openNewPrivateFile(file)) {
					// Empty content prepares the name without replacing any previous contents.
				} catch (FileAlreadyExistsException exists) {
					NamedTempFiles.checkFileIfPresent(file);
				}
			} else {
				NamedTempFiles.checkFileIfPresent(file);
				byte[] bytes = Native.string2utf8Bytes(content);
				writeCompleteFile(file, () -> new ByteArrayInputStream(bytes), bytes.length, bytes.length, new byte[32768], 0, Publication.REPLACE);
			}
			return file.toFile();
		} catch (IOException | InvalidPathException | SecurityException | UnsupportedOperationException e) {
			return new UnavailableTempFile(name);
		}
	}

	private static OutputStream openNewPrivateFile(Path file) throws IOException {
		Set<StandardOpenOption> options = EnumSet.of(StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE);
		if (file.getFileSystem().supportedFileAttributeViews().contains("posix")) {
			return Channels.newOutputStream(Files.newByteChannel(file, options,
				PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------"))));
		}
		return Channels.newOutputStream(Files.newByteChannel(file, options));
	}

	private static long fileLimit(String property, long defaultValue) throws IOException {
		String value = System.getProperty(property);
		if (value == null) return defaultValue;
		try {
			long limit = Long.parseLong(value);
			if (limit >= 0) return limit;
		} catch (NumberFormatException ignored) {
		}
		throw new FileConstraintException("Invalid limit: " + property);
	}

	private static class FileConstraintException extends IOException {
		FileConstraintException(String message) { super(message); }
	}

	private interface InputSource {
		InputStream open() throws IOException;
	}

	private enum Publication { REPLACE, CREATE_NEW, PRESERVE_ACCESS }

	// Commit a single complete file. The caller supplies a stable destination directory.
	private static long writeCompleteFile(Path target, InputSource source, long expected, long limit, byte[] buffer, long deadline, Publication publication) throws IOException {
		if (expected > limit) throw new FileConstraintException("File size limit exceeded");
		if (expected >= 0) limit = expected;
		try {
			if (!Files.readAttributes(target, BasicFileAttributes.class, LinkOption.NOFOLLOW_LINKS).isRegularFile()) {
				throw new FileConstraintException("Expected a regular destination file");
			}
		} catch (NoSuchFileException absent) {
			// New destination.
		}
		if (publication == Publication.PRESERVE_ACCESS) {
			// Apply the final mode only after the transfer finishes, inside an inaccessible directory.
			Path dir = Files.createTempDirectory(target.getParent(), ".flow-", PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rwx------")));
			try {
				return writeAndPublish(dir.resolve("data"), target, source, expected, limit, buffer, deadline, publication);
			} finally {
				// Failure to remove an empty staging directory must not undo the reported publication.
				try { Files.deleteIfExists(dir); } catch (IOException | SecurityException ignored) { }
			}
		}
		return writeAndPublish(target.resolveSibling(".flow-" + UUID.randomUUID()), target, source, expected, limit, buffer, deadline, publication);
	}

	private static long writeAndPublish(Path stage, Path target, InputSource source, long expected, long limit, byte[] buffer, long deadline, Publication publication) throws IOException {
		OutputStream stream = openNewPrivateFile(stage);
		long written = 0;
		try {
			try (OutputStream out = stream; InputStream in = source.open()) {
				int count;
				while ((count = in.read(buffer)) != -1) {
					if (deadline != 0 && System.nanoTime() - deadline >= 0) throw new FileConstraintException("Download timed out");
					if (count > limit - written) throw new FileConstraintException("File size limit exceeded");
					out.write(buffer, 0, count);
					written += count;
				}
			}
			if (expected >= 0 && expected != written) throw new FileConstraintException("File length did not match");
			if (deadline != 0 && System.nanoTime() - deadline >= 0) throw new FileConstraintException("Download timed out");
			if (publication == Publication.CREATE_NEW) {
				// Another user may have created the destination during a download into shared temp storage.
				Files.createLink(target, stage);
				Files.delete(stage);
			} else {
				if (publication == Publication.PRESERVE_ACCESS) {
					try { DownloadPermissions.apply(target, stage); }
					catch (IOException e) { throw new FileConstraintException("Could not preserve download permissions"); }
				}
				Files.move(stage, target, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
			}
		} catch (IOException | RuntimeException e) {
			Files.deleteIfExists(stage);
			throw e;
		}
		return written;
	}

	public static Object extractZipFile(String zipFileName, String outputDir, Func0<Object> onDone, Func1<Object,String> onError) {
		try {
			extractZip(zipFileName, outputDir);
		} catch (IOException | IllegalArgumentException | SecurityException e) {
			onError.invoke("Could not extract ZIP: " + e.getMessage());
			return null;
		}
		onDone.invoke();
		return null;
	}

	private static void extractZip(String zipFileName, String outputDir) throws IOException {
		try (ZipFile zipFile = new ZipFile(zipFileName)) {
			long maxEntries = fileLimit("flow.zip.maxEntries", 16384);
			long maxEntryBytes = fileLimit("flow.zip.maxEntryBytes", 256L << 20);
			long remaining = fileLimit("flow.zip.maxBytes", 1L << 30);
			if (zipFile.size() > maxEntries) throw new FileConstraintException("Too many ZIP entries");
			long declared = 0;
			Enumeration<? extends ZipEntry> entries = zipFile.entries();
			while (entries.hasMoreElements()) {
				long size = entries.nextElement().getSize();
				if (size < 0 || size > maxEntryBytes || size > remaining - declared) throw new FileConstraintException("ZIP size limit exceeded");
				declared += size;
			}
			Path destDir = new File(outputDir).getCanonicalFile().toPath();
			byte[] buffer = new byte[32768];
			entries = zipFile.entries();
			while (entries.hasMoreElements()) {
				ZipEntry entry = entries.nextElement();
				Path target = destDir.resolve(entry.getName()).toFile().getCanonicalFile().toPath();
				if (!target.startsWith(destDir) || target.equals(destDir)) throw new IOException("Expected an entry within the output directory");
				if (entry.isDirectory()) {
					Files.createDirectories(target);
				} else {
					Files.createDirectories(target.getParent());
					remaining -= writeCompleteFile(target, () -> zipFile.getInputStream(entry), entry.getSize(), Math.min(remaining, maxEntryBytes), buffer, 0, Publication.REPLACE);
				}
			}
		}
	}

	public static <T> Object readDownloadedZip(String url, Func1<T,String> read, Func1<Object,T> onDone, Func1<Object,String> onError) {
		T result;
		try {
			Path dir = Files.createTempDirectory("flow-zip-");
			try {
				Path archive = dir.resolve("archive.zip");
				download(new URI(url), archive, Publication.REPLACE);
				Path contents = Files.createDirectory(dir.resolve("contents"));
				extractZip(archive.toString(), contents.toString());
				result = read.invoke(contents.toString());
			} finally {
				// Only walk the newly allocated directory. The default walk does not follow links.
				Files.walkFileTree(dir, new SimpleFileVisitor<Path>() {
					@Override public FileVisitResult visitFile(Path file, BasicFileAttributes attrs) throws IOException {
						Files.delete(file);
						return FileVisitResult.CONTINUE;
					}
					@Override public FileVisitResult postVisitDirectory(Path directory, IOException error) throws IOException {
						if (error != null) throw error;
						Files.delete(directory);
						return FileVisitResult.CONTINUE;
					}
				});
			}
		} catch (IOException | URISyntaxException | RuntimeException e) {
			onError.invoke("Could not read downloaded ZIP: " + fileError(e));
			return null;
		}
		onDone.invoke(result);
		return null;
	}
}
