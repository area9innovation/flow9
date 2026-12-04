package com.area9innovation.flow;

import java.io.IOException;
import java.lang.management.ManagementFactory;
import java.nio.file.InvalidPathException;
import java.nio.file.Path;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import javax.management.JMException;
import javax.management.ObjectName;

final class WindowsSystemDirectory {
	private static final Pattern CORE_MODULE = Pattern.compile(
		"^(?:0x)?[0-9a-f]+ - (?:0x)?[0-9a-f]+[ \\t]+([a-z]:\\\\[^\\t\\r\\n]+)\\\\(kernel32|ntdll)\\.dll$", Pattern.CASE_INSENSITIVE);
	private static Path loadedSystemDirectory;

	// HotSpot's local VM.dynlibs diagnostic uses EnumProcessModules/GetModuleFileNameEx
	// on Windows. Use the mapped OS images, not the environment or executable search path.
	private static synchronized Path loadedDirectory() throws IOException {
		if (loadedSystemDirectory == null) {
			try {
				Object modules = ManagementFactory.getPlatformMBeanServer().invoke(
					new ObjectName("com.sun.management:type=DiagnosticCommand"), "vmDynlibs", null, null);
				if (!(modules instanceof String)) throw new IOException("Windows module inventory unavailable");
				Path directory = Path.of(directoryFromModules((String)modules));
				if (!directory.isAbsolute() || directory.getParent() == null) throw new IOException("Windows system directory unavailable");
				loadedSystemDirectory = directory.toRealPath();
			} catch (JMException | RuntimeException | LinkageError e) {
				throw new IOException("Windows system directory unavailable", e);
			}
		}
		return loadedSystemDirectory;
	}

	static String directoryFromModules(String report) throws IOException {
		String directory = null;
		boolean kernel = false, nt = false;
		for (String line : report.lines().toList()) {
			String name = line.substring(line.lastIndexOf('\\') + 1);
			if (!name.equalsIgnoreCase("ntdll.dll") && !name.equalsIgnoreCase("kernel32.dll")) continue;
			Matcher match = CORE_MODULE.matcher(line);
			if (!match.matches()) throw new IOException("Unrecognized Windows system module record");
			if (directory != null && !directory.equalsIgnoreCase(match.group(1))) throw new IOException("Inconsistent Windows system modules");
			directory = match.group(1);
			if (match.group(2).equalsIgnoreCase("kernel32")) kernel = true; else nt = true;
		}
		if (!kernel || !nt) throw new IOException("Windows system modules unavailable");
		return directory;
	}

	static Path verifier() throws IOException {
		return verifier(System.getenv("SystemRoot"), loadedDirectory());
	}

	static Path verifier(String systemRoot, Path loadedDirectory) throws IOException {
		try {
			if (systemRoot == null || !loadedDirectory.isAbsolute() || !Path.of(systemRoot).normalize().equals(loadedDirectory.getParent())) {
				throw new IOException("Windows system directory unavailable");
			}
			return loadedDirectory.resolve("WindowsPowerShell").resolve("v1.0").resolve("powershell.exe");
		} catch (InvalidPathException e) {
			throw new IOException("Windows system directory unavailable", e);
		}
	}
}
