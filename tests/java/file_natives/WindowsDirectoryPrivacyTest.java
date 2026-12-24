package com.area9innovation.flow;

import java.io.IOException;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.Arrays;

// Exercises the decision made from the complete Windows descriptor report, on any JDK.
public class WindowsDirectoryPrivacyTest {
	private static final String USER = "S-1-5-21-12-34-56-1001";
	private static final String SYSTEM = "S-1-5-18", ADMINS = "S-1-5-32-544", CREATOR = "S-1-3-0";
	private static final String USER_FULL = "0 3 2032127 " + USER;

	private static String report(String owner, String... entries) {
		return USER + "\n" + owner + "\n" + entries.length + "\n" + String.join("\n", entries);
	}

	private static void rejects(String report, boolean root) throws Exception {
		try {
			WindowsDirectoryPrivacy.verifiedAccount(report, root);
			throw new AssertionError("Expected inconclusive or non-private ACL to be rejected");
		} catch (IOException expected) {
		}
	}

	private static void checkSystemDirectory() throws IOException {
		String directory = "D:\\Windows\\System32";
		String kernel = "0x00001000 - 0x00002000 \t" + directory + "\\KERNEL32.DLL\n";
		String nt = "0x00002000 - 0x00003000 \t" + directory + "\\ntdll.dll\n";
		if (!directory.equals(WindowsSystemDirectory.directoryFromModules(nt + kernel))) throw new AssertionError("system modules");
		for (String incomplete : new String[]{kernel, "", kernel + nt.replace("D:", "E:"), kernel + nt + "unknown\\ntdll.dll"}) {
			try {
				WindowsSystemDirectory.directoryFromModules(incomplete);
				throw new AssertionError("expected unavailable system directory");
			} catch (IOException expected) { }
		}
		Path root = Path.of("Windows").toAbsolutePath(), system = root.resolve("System32");
		Path shell = WindowsSystemDirectory.verifier(root.toString(), system);
		if (!shell.equals(system.resolve("WindowsPowerShell/v1.0/powershell.exe"))) throw new AssertionError("verifier location");
		for (String hint : new String[]{null, "", "relative", "\"" + root + "\"", "\0", root.resolveSibling("other").toString()}) {
			try {
				WindowsSystemDirectory.verifier(hint, system);
				throw new AssertionError("expected rejected system-root hint");
			} catch (IOException expected) { }
		}
	}

	public static void main(String[] args) throws Exception {
		checkSystemDirectory();
		String inherited = report(USER, "0 0 2032127 " + USER, "0 11 2032127 " + CREATOR, "0 3 2032127 " + SYSTEM);
		if (!WindowsDirectoryPrivacy.verifiedAccount(inherited, false).equals(USER)) throw new AssertionError("creator inheritance");
		String systemRoot = report(ADMINS, USER_FULL, "0 3 2032127 " + ADMINS);
		ByteArrayOutputStream stream = new ByteArrayOutputStream();
		try (DataOutputStream out = new DataOutputStream(stream)) {
			for (String entry : new String[]{systemRoot, inherited}) {
				byte[] bytes = entry.getBytes(StandardCharsets.US_ASCII);
				out.writeInt(bytes.length);
				out.write(bytes);
			}
		}
		byte[] both = stream.toByteArray();
		try (DataInputStream reports = new DataInputStream(new ByteArrayInputStream(both))) {
			if (!WindowsDirectoryPrivacy.readReport(reports, true).equals(USER) || !WindowsDirectoryPrivacy.readReport(reports, false).equals(USER)) {
				throw new AssertionError("ordered directory checks");
			}
		}
		try (DataInputStream unfinished = new DataInputStream(new ByteArrayInputStream(Arrays.copyOf(both, both.length - 1)))) {
			WindowsDirectoryPrivacy.readReport(unfinished, true);
			WindowsDirectoryPrivacy.readReport(unfinished, false);
			throw new AssertionError("expected incomplete verifier response");
		} catch (IOException expected) { }
		if (!WindowsDirectoryPrivacy.verifiedAccount(systemRoot, true).equals(USER)) throw new AssertionError("privileged root owner");
		rejects(systemRoot, false);
		rejects(report(USER), true);
		rejects(report(USER, USER_FULL).replace("\n1\n", "\n2\n"), false); // Incomplete report.
		rejects(report(USER, USER_FULL, "5 0 1 " + USER), false); // Object-specific ACE, outside the supported policy.
		rejects(report(USER, USER_FULL, "0 0 1 S-1-5-32-545"), false);
		rejects(report(USER, USER_FULL, "0 3 2032127 " + CREATOR), false); // Creator grant is only valid when inherit-only.
		rejects(report(USER, "0 0 2032127 " + USER), false); // No private grant for files created here.
		rejects(report(USER, "0 11 2032127 " + CREATOR), false); // No grant to this account on the directory itself.
		// Localized display labels are not evidence of SID identity.
		rejects(report("BUILTIN\\Administrateurs", USER_FULL), true);
		System.out.println("Windows directory privacy policy checks passed");
	}
}
