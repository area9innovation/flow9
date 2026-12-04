package com.area9innovation.flow;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.nio.file.attribute.*;
import java.util.Set;
import java.util.UUID;

/** Restart-stable named files. The shared temp directory itself is never a named slot. */
final class NamedTempFiles {
	private static final Set<PosixFilePermission> PRIVATE_DIR = PosixFilePermissions.fromString("rwx------");

	private static UserPrincipal currentUser(Path path) throws IOException {
		String user = ProcessHandle.current().info().user().orElseThrow(() -> new IOException("Cannot determine process owner"));
		return path.getFileSystem().getUserPrincipalLookupService().lookupPrincipalByName(user);
	}

	private static Path namespace(Path root, String accountId) {
		UUID id = UUID.nameUUIDFromBytes(accountId.getBytes(StandardCharsets.UTF_8));
		return root.resolve(".flow9-named-" + id);
	}

	private static String checkDirectory(Path dir, boolean tempRoot, WindowsDirectoryPrivacy windows) throws IOException {
		BasicFileAttributes type = Files.readAttributes(dir, BasicFileAttributes.class, LinkOption.NOFOLLOW_LINKS);
		if (!type.isDirectory() || type.isOther()) throw new IOException("Expected a directory");
		if (dir.getFileSystem().supportedFileAttributeViews().contains("posix")) {
			UserPrincipal user = currentUser(dir);
			PosixFileAttributes attrs = Files.readAttributes(dir, PosixFileAttributes.class, LinkOption.NOFOLLOW_LINKS);
			if (tempRoot && dir.getFileSystem().supportedFileAttributeViews().contains("unix")) {
				// A system temporary directory may permit shared creation, but not removal of other users' entries.
				int mode = (Integer)Files.getAttribute(dir, "unix:mode");
				int uid = (Integer)Files.getAttribute(dir, "unix:uid");
				if ((uid == 0 || attrs.owner().equals(user)) && ((mode & 0022) == 0 || (mode & 01000) != 0)) return user.getName();
			} else if (attrs.owner().equals(user) && attrs.permissions().equals(PRIVATE_DIR)) {
				return user.getName();
			}
		} else if (dir.getFileSystem() == FileSystems.getDefault() && "\\".equals(dir.getFileSystem().getSeparator())
				&& Files.getFileStore(dir).supportsFileAttributeView(AclFileAttributeView.class)) {
			return windows.verify(dir, tempRoot);
		}
		throw new IOException("Unsafe named temporary directory");
	}

	private static void ensurePrivateDirectory(Path dir, WindowsDirectoryPrivacy windows) throws IOException {
		try {
			if (dir.getFileSystem().supportedFileAttributeViews().contains("posix")) {
				Files.createDirectory(dir, PosixFilePermissions.asFileAttribute(PRIVATE_DIR));
			} else {
				Files.createDirectory(dir);
			}
		} catch (FileAlreadyExistsException existing) {
			// Another call or a previous JVM may have already created this directory.
		}
		checkDirectory(dir, false, windows);
	}

	static Path slot(String name) throws IOException {
		Path root = Paths.get(System.getProperty("java.io.tmpdir")).toRealPath();
		try (WindowsDirectoryPrivacy windows = new WindowsDirectoryPrivacy()) {
			Path namespace = namespace(root, checkDirectory(root, true, windows));
			ensurePrivateDirectory(namespace, windows);
			// Consumers may keep auxiliary files beside a named file. Isolate distinct logical names.
			Path directory = namespace.resolve(name);
			ensurePrivateDirectory(directory, windows);
			return directory.resolve(name);
		}
	}

	static boolean allowsDownload(Path root, Path parent) throws IOException {
		if (!parent.startsWith(root)) return false;
		try (WindowsDirectoryPrivacy windows = new WindowsDirectoryPrivacy()) {
			String accountId = checkDirectory(root, true, windows);
			if (parent.equals(root)) return true;
			Path namespace = namespace(root, accountId);
			if (!parent.startsWith(namespace) || parent.equals(namespace)) return false;
			checkDirectory(namespace, false, windows);
			checkDirectory(namespace.resolve(namespace.relativize(parent).getName(0)), false, windows);
			return true;
		}
	}

	static boolean checkFileIfPresent(Path file) throws IOException {
		try {
			BasicFileAttributes attrs = Files.readAttributes(file, BasicFileAttributes.class, LinkOption.NOFOLLOW_LINKS);
			if (!attrs.isRegularFile() || !Files.getOwner(file, LinkOption.NOFOLLOW_LINKS).equals(currentUser(file))) {
				throw new IOException("Expected an owned regular file");
			}
			return true;
		} catch (NoSuchFileException absent) {
			return false;
		}
	}

	static boolean isSharedDirectory(Path dir) throws IOException {
		if (!dir.getFileSystem().supportedFileAttributeViews().contains("posix")) return false;
		Set<PosixFilePermission> mode = Files.getPosixFilePermissions(dir);
		return mode.contains(PosixFilePermission.GROUP_WRITE) || mode.contains(PosixFilePermission.OTHERS_WRITE);
	}
}
