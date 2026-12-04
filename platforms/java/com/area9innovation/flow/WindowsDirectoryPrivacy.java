package com.area9innovation.flow;

import java.io.BufferedWriter;
import java.io.DataInputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.Base64;
import java.util.List;
import java.util.concurrent.TimeUnit;
import java.util.regex.Pattern;

final class WindowsDirectoryPrivacy implements AutoCloseable {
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
		    $stdout = [Console]::OpenStandardOutput()
		    while ($null -ne ($request = [Console]::ReadLine())) {
		        $directory = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($request))
		        $raw = $util.GetSecurityDescriptor($directory, 1, 2)  # ADS_PATH_FILE, ADS_SD_FORMAT_RAW
		        [byte[]]$bytes = foreach ($octet in $raw) { [int]$octet -band 255 }
		        $sd = [System.Security.AccessControl.RawSecurityDescriptor]::new($bytes, 0)
		        if (($sd.ControlFlags -band 4) -eq 0 -or $null -eq $sd.DiscretionaryAcl -or $null -eq $sd.Owner) { exit 1 }
		        $lines = @(
		            [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
		            $sd.Owner.Value
		            $sd.DiscretionaryAcl.Count
		            foreach ($ace in $sd.DiscretionaryAcl) {
		                if ($ace -isnot [System.Security.AccessControl.CommonAce] -or $ace.IsCallback -or $ace.OpaqueLength -ne 0) { exit 1 }
		                '{0} {1} {2} {3}' -f [int]$ace.AceType, [int]$ace.AceFlags, $ace.AccessMask, $ace.SecurityIdentifier.Value
		            }
		        )
		        $payload = [Text.Encoding]::ASCII.GetBytes(($lines -join [Environment]::NewLine))
		        $length = [BitConverter]::GetBytes([Net.IPAddress]::HostToNetworkOrder($payload.Length))
		        $stdout.Write($length, 0, 4)
		        $stdout.Write($payload, 0, $payload.Length)
		        $stdout.Flush()
		    }
		    exit 0
		} catch { exit 1 }
		""";

	private Process process;
	private BufferedWriter requests;
	private DataInputStream responses;

	private void start() throws IOException {
		Path shell;
		try {
			shell = WindowsSystemDirectory.verifier();
		} catch (LinkageError unavailable) {
			throw new IOException("Windows system directory lookup is unavailable", unavailable);
		}
		ProcessBuilder builder = new ProcessBuilder(shell.toString(), "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", READ_DESCRIPTOR);
		builder.directory(shell.getParent().toFile());
		builder.redirectError(ProcessBuilder.Redirect.DISCARD);
		process = builder.start();
		process.onExit().orTimeout(10, TimeUnit.SECONDS).exceptionally(error -> process.destroyForcibly());
		requests = process.outputWriter(StandardCharsets.US_ASCII);
		responses = new DataInputStream(process.getInputStream());
	}

	String verify(Path directory, boolean tempRoot) throws IOException {
		if (process == null) start();
		requests.write(Base64.getEncoder().encodeToString(directory.toString().getBytes(StandardCharsets.UTF_8)));
		requests.newLine();
		requests.flush();
		return readReport(responses, tempRoot);
	}

	static String readReport(DataInputStream responses, boolean tempRoot) throws IOException {
		int length = responses.readInt();
		if (length <= 0 || length > 512 * 1024) throw new IOException("Invalid directory ACL report size");
		byte[] report = new byte[length];
		responses.readFully(report);
		return verifiedAccount(new String(report, StandardCharsets.US_ASCII), tempRoot);
	}

	@Override public void close() throws IOException {
		if (process == null) return;
		try (DataInputStream in = responses) {
			if (requests == null) return;
			requests.close(); // EOF ends this operation's request loop.
			if (process.waitFor() != 0) throw new IOException("Windows directory verifier failed");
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
