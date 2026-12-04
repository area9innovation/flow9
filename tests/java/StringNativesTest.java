import com.area9innovation.flow.Native;
import java.util.Locale;

public class StringNativesTest {
	public static void main(String[] args) {
		for (String empty : new String[]{"", new String()}) {
			if (Native.strRangeIndexOf(empty, "", 0, 0) != -1 || Native.strRangeIndexOf(empty, "x", 0, 1) != -1) {
				throw new AssertionError("empty haystack");
			}
		}

		Locale locale = Locale.getDefault();
		String os = System.getProperty("os.name");
		try {
			Locale.setDefault(Locale.forLanguageTag("tr"));
			System.setProperty("os.name", "AIX");
			if (!Native.getTargetName().equals("aix,java")) throw new AssertionError("target name");
			if (!Native.toLowerCase("I").equals("ı") || !Native.toUpperCase("i").equals("İ")) {
				throw new AssertionError("default locale case mapping");
			}
		} finally {
			System.setProperty("os.name", os);
			Locale.setDefault(locale);
		}
	}
}
