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

	private static Path namespace(Path root, UserPrincipal user) {
		UUID id = UUID.nameUUIDFromBytes(user.getName().getBytes(StandardCharsets.UTF_8));
		return root.resolve(".flow9-named-" + id);
	}

	private static boolean systemAccount(UserPrincipal account) {
		String name = account.getName();
		return "NT AUTHORITY\\SYSTEM".equalsIgnoreCase(name) || "BUILTIN\\Administrators".equalsIgnoreCase(name);
	}

	private static void checkDirectory(Path dir, UserPrincipal user, boolean tempRoot) throws IOException {
		BasicFileAttributes type = Files.readAttributes(dir, BasicFileAttributes.class, LinkOption.NOFOLLOW_LINKS);
		if (!type.isDirectory() || type.isOther()) throw new IOException("Expected a directory");
		if (dir.getFileSystem().supportedFileAttributeViews().contains("posix")) {
			PosixFileAttributes attrs = Files.readAttributes(dir, PosixFileAttributes.class, LinkOption.NOFOLLOW_LINKS);
			if (tempRoot && dir.getFileSystem().supportedFileAttributeViews().contains("unix")) {
				// A system temporary directory may permit shared creation, but not removal of other users' entries.
				int mode = (Integer)Files.getAttribute(dir, "unix:mode");
				int uid = (Integer)Files.getAttribute(dir, "unix:uid");
				if ((uid == 0 || attrs.owner().equals(user)) && ((mode & 0022) == 0 || (mode & 01000) != 0)) return;
			} else if (attrs.owner().equals(user) && attrs.permissions().equals(PRIVATE_DIR)) {
				return;
			}
		} else {
			// On Windows use the account's protected temporary directory and its inherited ACL.
			AclFileAttributeView acl = Files.getFileAttributeView(dir, AclFileAttributeView.class, LinkOption.NOFOLLOW_LINKS);
			if (acl != null && (acl.getOwner().equals(user) || (tempRoot && systemAccount(acl.getOwner())))) {
				for (AclEntry entry : acl.getAcl()) {
					if (entry.type() != AclEntryType.ALLOW || entry.principal().equals(user) || systemAccount(entry.principal())) continue;
					if (entry.flags().contains(AclEntryFlag.INHERIT_ONLY) && "CREATOR OWNER".equalsIgnoreCase(entry.principal().getName())) continue;
					throw new IOException("Expected an account-private directory");
				}
				return;
			}
		}
		throw new IOException("Unsafe named temporary directory");
	}

	private static void ensurePrivateDirectory(Path dir, UserPrincipal user) throws IOException {
		try {
			if (dir.getFileSystem().supportedFileAttributeViews().contains("posix")) {
				Files.createDirectory(dir, PosixFilePermissions.asFileAttribute(PRIVATE_DIR));
			} else {
				Files.createDirectory(dir);
			}
		} catch (FileAlreadyExistsException existing) {
			// Another call or a previous JVM may have already created this directory.
		}
		checkDirectory(dir, user, false);
	}

	static Path slot(String name) throws IOException {
		Path root = Paths.get(System.getProperty("java.io.tmpdir")).toRealPath();
		UserPrincipal user = currentUser(root);
		checkDirectory(root, user, true);
		Path namespace = namespace(root, user);
		ensurePrivateDirectory(namespace, user);
		// Consumers may keep auxiliary files beside a named file. Isolate distinct logical names.
		Path directory = namespace.resolve(name);
		ensurePrivateDirectory(directory, user);
		return directory.resolve(name);
	}

	static boolean allowsDownload(Path root, Path parent) throws IOException {
		if (!parent.startsWith(root)) return false;
		UserPrincipal user = currentUser(root);
		checkDirectory(root, user, true);
		if (parent.equals(root)) return true;
		Path namespace = namespace(root, user);
		if (!parent.startsWith(namespace) || parent.equals(namespace)) return false;
		checkDirectory(namespace, user, false);
		checkDirectory(namespace.resolve(namespace.relativize(parent).getName(0)), user, false);
		return true;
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
