package com.area9innovation.flow;

import java.io.IOException;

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

	public static void main(String[] args) throws Exception {
		String inherited = report(USER, "0 0 2032127 " + USER, "0 11 2032127 " + CREATOR, "0 3 2032127 " + SYSTEM);
		if (!WindowsDirectoryPrivacy.verifiedAccount(inherited, false).equals(USER)) throw new AssertionError("creator inheritance");
		String systemRoot = report(ADMINS, USER_FULL, "0 3 2032127 " + ADMINS);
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
