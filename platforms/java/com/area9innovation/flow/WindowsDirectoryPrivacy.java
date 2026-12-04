package com.area9innovation.flow;

import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.List;
import java.util.concurrent.TimeUnit;
import java.util.regex.Pattern;

final class WindowsDirectoryPrivacy {
	private static final String SYSTEM = "S-1-5-18", ADMINISTRATORS = "S-1-5-32-544", CREATOR_OWNER = "S-1-3-0";
	private static final int OBJECT_INHERIT = 1, INHERIT_ONLY = 8;
	private static final Pattern SID = Pattern.compile("S-1-[0-9]+(?:-[0-9]+){1,15}");

	// AclFileAttributeView does not expose all Windows ACE types or distinguish a null DACL.
	// Read the raw owner and DACL using the Windows ADSI file API. RawSecurityDescriptor
	// enumerates the recorded ACEs; refuse any that cannot be represented in the report.
	private static final String READ_DESCRIPTOR = """
		$ErrorActionPreference = 'Stop'
		try {
		    [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::InvariantCulture
		    $util = [Activator]::CreateInstance([Type]::GetTypeFromProgID('ADsSecurityUtility', $true))
		    $util.SecurityMask = 5  # OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION
		    $raw = $util.GetSecurityDescriptor($env:FLOW9_ACL_DIRECTORY, 1, 2)  # ADS_PATH_FILE, ADS_SD_FORMAT_RAW
		    [byte[]]$bytes = foreach ($octet in $raw) { [int]$octet -band 255 }
		    $sd = [System.Security.AccessControl.RawSecurityDescriptor]::new($bytes, 0)
		    if (($sd.ControlFlags -band 4) -eq 0 -or $null -eq $sd.DiscretionaryAcl -or $null -eq $sd.Owner) { exit 1 }
		    [Console]::WriteLine([System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
		    [Console]::WriteLine($sd.Owner.Value)
		    [Console]::WriteLine($sd.DiscretionaryAcl.Count)
		    foreach ($ace in $sd.DiscretionaryAcl) {
		        if ($ace -isnot [System.Security.AccessControl.CommonAce] -or $ace.IsCallback -or $ace.OpaqueLength -ne 0) { exit 1 }
		        [Console]::WriteLine(('{0} {1} {2} {3}' -f [int]$ace.AceType, [int]$ace.AceFlags, $ace.AccessMask, $ace.SecurityIdentifier.Value))
		    }
		    exit 0
		} catch { exit 1 }
		""";

	static String verify(Path directory, boolean tempRoot) throws IOException {
		String systemRoot = System.getenv("SystemRoot");
		if (systemRoot == null || !Path.of(systemRoot).isAbsolute()) throw new IOException("Windows system directory unavailable");
		Path shell = Path.of(systemRoot, "System32", "WindowsPowerShell", "v1.0", "powershell.exe");
		ProcessBuilder builder = new ProcessBuilder(shell.toString(), "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", READ_DESCRIPTOR);
		builder.directory(shell.getParent().toFile());
		builder.environment().put("FLOW9_ACL_DIRECTORY", directory.toString());
		builder.redirectError(ProcessBuilder.Redirect.DISCARD);
		Process process = builder.start();
		process.onExit().orTimeout(10, TimeUnit.SECONDS).exceptionally(error -> process.destroyForcibly());
		try (InputStream stdout = process.getInputStream()) {
			// A Windows ACL is at most 64 KiB before rendering numeric SID and ACE fields.
			int maxReport = 512 * 1024;
			byte[] output = stdout.readNBytes(maxReport + 1);
			if (output.length > maxReport || process.waitFor() != 0) throw new IOException("Could not verify Windows directory ACL");
			return verifiedAccount(new String(output, StandardCharsets.US_ASCII), tempRoot);
		} catch (InterruptedException e) {
			Thread.currentThread().interrupt();
			throw new IOException("Interrupted during Windows directory verification", e);
		} finally {
			if (process.isAlive()) process.destroyForcibly();
		}
	}

	static String verifiedAccount(String report, boolean tempRoot) throws IOException {
		List<String> lines = report.lines().toList();
		if (lines.size() < 4) throw new IOException("Missing directory ACL");
		String user = lines.get(0), owner = lines.get(1);
		if (!SID.matcher(user).matches() || !(user.equals(owner) || (tempRoot && privileged(owner)))) {
			throw new IOException("Unexpected directory owner");
		}
		boolean accountGrant = false, fileGrant = false;
		try {
			if (Integer.parseInt(lines.get(2)) != lines.size() - 3) throw new IOException("Incomplete directory ACL");
			for (String line : lines.subList(3, lines.size())) {
				String[] fields = line.split(" ", -1);
				if (fields.length != 4 || !SID.matcher(fields[3]).matches()) throw new IOException("Unknown directory ACE");
				int type = Integer.parseInt(fields[0]), flags = Integer.parseInt(fields[1]), mask = Integer.parseInt(fields[2]);
				if ((flags & ~0x1f) != 0) throw new IOException("Unknown ACE flags");
				if (type == 1) continue; // Ordinary access-denied ACE.
				if (type != 0) throw new IOException("Unknown directory ACE");
				String sid = fields[3];
				boolean inheritOnly = (flags & INHERIT_ONLY) != 0;
				boolean creator = CREATOR_OWNER.equals(sid) && inheritOnly;
				if (!(user.equals(sid) || privileged(sid) || creator)) throw new IOException("Expected private directory grants");
				if (mask != 0 && user.equals(sid) && !inheritOnly) accountGrant = true;
				if (mask != 0 && (user.equals(sid) || creator) && (flags & OBJECT_INHERIT) != 0) fileGrant = true;
			}
		} catch (NumberFormatException e) {
			throw new IOException("Invalid directory ACL", e);
		}
		if (!accountGrant || !fileGrant) throw new IOException("Missing account or inherited file grant");
		return user;
	}

	private static boolean privileged(String sid) {
		return SYSTEM.equals(sid) || ADMINISTRATORS.equals(sid);
	}
}
