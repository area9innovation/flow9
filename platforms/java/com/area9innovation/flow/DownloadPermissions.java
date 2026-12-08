package com.area9innovation.flow;

import java.io.IOException;
import java.nio.file.*;
import java.util.Set;
import java.util.concurrent.TimeUnit;

/** Preserve ordinary data-file access without treating a POSIX ACL mask as a group grant. */
final class DownloadPermissions {
	private static final Set<String> LOCAL_STORES = Set.of("ext2", "ext3", "ext4", "tmpfs", "xfs", "btrfs");
	private static final Path PYTHON = Path.of("/usr/bin/python3");

	static boolean hasSharedMode(Path target) throws IOException {
		if (!target.getFileSystem().supportedFileAttributeViews().contains("unix")) return false;
		int mode = (Integer)Files.getAttribute(target, "unix:mode", LinkOption.NOFOLLOW_LINKS);
		if ((mode & 0077) == 0) return false;
		if ((mode & 07111) != 0 || !"Linux".equals(System.getProperty("os.name")) || !LOCAL_STORES.contains(Files.getFileStore(target).type()) || !Files.isExecutable(PYTHON)) {
			throw new IOException("Cannot preserve shared export permissions");
		}
		return true;
	}

	// NIO's Linux user-attribute view cannot see system ACLs or security labels. Work on open
	// descriptors; do not publish if either inode has an unrecognized policy.
	private static final String RESTORE = """
		import os, stat, sys
		flags = os.O_NOFOLLOW | os.O_NONBLOCK
		try:
		    source = os.open(sys.argv[1], os.O_RDONLY | flags)
		except PermissionError:
		    # A write-only publisher can still inspect the inode. Never truncate or write to it.
		    source = os.open(sys.argv[1], os.O_WRONLY | flags)
		stage = os.open(sys.argv[2], os.O_RDONLY | flags)
		old, new = os.fstat(source), os.fstat(stage)
		parent = os.stat(os.path.dirname(sys.argv[2]), follow_symlinks=False)
		if not stat.S_ISDIR(parent.st_mode) or parent.st_uid != os.geteuid() or parent.st_mode & 0o077:
		    sys.exit(1)
		if not (stat.S_ISREG(old.st_mode) and stat.S_ISREG(new.st_mode) and old.st_uid == new.st_uid == os.geteuid() and old.st_dev == new.st_dev):
		    sys.exit(1)
		mode = stat.S_IMODE(old.st_mode)
		if mode & ~0o666 or old.st_nlink != 1 or new.st_nlink != 1:
		    sys.exit(1)
		acl, label = 'system.posix_acl_access', 'security.selinux'
		old_attrs, new_attrs = set(os.listxattr(source)), set(os.listxattr(stage))
		if (old_attrs | new_attrs) - {acl, label}:
		    sys.exit(1)
		def attribute(fd, names, key):
		    return os.getxattr(fd, key) if key in names else None
		if attribute(source, old_attrs, label) != attribute(stage, new_attrs, label):
		    sys.exit(1)
		access = attribute(source, old_attrs, acl)
		if old.st_gid != new.st_gid:
		    os.fchown(stage, -1, old.st_gid)
		if access is None and acl in new_attrs:
		    os.removexattr(stage, acl)
		os.fchmod(stage, mode)
		if access is not None:
		    os.setxattr(stage, acl, access)
		final = os.fstat(stage)
		final_attrs = set(os.listxattr(stage))
		live = os.stat(sys.argv[1], follow_symlinks=False)
		if (final.st_gid != old.st_gid or stat.S_IMODE(final.st_mode) != mode or
		        final_attrs != old_attrs or attribute(stage, final_attrs, acl) != access or
		        attribute(stage, final_attrs, label) != attribute(source, old_attrs, label) or
		        not os.path.samestat(live, old) or live.st_ctime_ns != old.st_ctime_ns):
		    sys.exit(1)
		""";

	static void apply(Path target, Path stage) throws IOException {
		Process process = new ProcessBuilder(PYTHON.toString(), "-I", "-S", "-c", RESTORE, target.toString(), stage.toString())
			.redirectOutput(ProcessBuilder.Redirect.DISCARD).redirectError(ProcessBuilder.Redirect.DISCARD).start();
		try {
			if (!process.waitFor(5, TimeUnit.SECONDS) || process.exitValue() != 0) throw new IOException("Could not preserve download permissions");
		} catch (InterruptedException e) {
			Thread.currentThread().interrupt();
			throw new IOException("Interrupted while preserving download permissions", e);
		} finally {
			if (process.isAlive()) process.destroyForcibly();
		}
	}
}
