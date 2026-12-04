import com.area9innovation.flow.Native;
import java.io.ByteArrayOutputStream;
import java.io.DataOutputStream;
import java.nio.charset.Charset;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Arrays;

public class FileTextTest {
	private static void check(boolean ok, String name) {
		if (!ok) throw new AssertionError(name);
	}

	public static void main(String[] args) throws Exception {
		Path dir = Files.createTempDirectory("flow-text-test");
		Path file = dir.resolve("text");
		String path = file.toString();
		try {
			check(Native.getFileContent(path).isEmpty(), "missing file");
			check(Native.getFileContent("\u0000").isEmpty(), "invalid path");
			check(Native.getFileContent(dir.toString()).isEmpty(), "directory");
			Files.createFile(file);
			check(Native.getFileContent(path).isEmpty(), "empty file");

			String sample = "Flow café € 😀\u0000!";
			check(Native.setFileContent(path, sample), "write UTF-8");
			check(Arrays.equals(Files.readAllBytes(file), sample.getBytes(StandardCharsets.UTF_8)), "UTF-8 bytes");
			check(Native.getFileContent(path).equals(sample), "UTF-8 round trip");
			Files.writeString(file, "\uFEFF" + sample, StandardCharsets.UTF_8);
			check(Native.getFileContent(path).equals("\uFEFF" + sample), "UTF-8 initial U+FEFF is content");

			check(Native.setFileContentUTF16(path, sample), "write UTF-16LE with BOM");
			check(Arrays.equals(Files.readAllBytes(file), ("\uFEFF" + sample).getBytes(StandardCharsets.UTF_16LE)), "UTF-16LE bytes");
			check(Native.getFileContent(path).equals(sample), "UTF-16LE round trip");
			Files.write(file, sample.getBytes(StandardCharsets.UTF_16)); // Big-endian with BOM
			check(Native.getFileContent(path).equals(sample), "UTF-16BE round trip");
			for (Charset encoding : new Charset[]{StandardCharsets.UTF_16LE, StandardCharsets.UTF_16BE}) {
				Files.write(file, "\uFEFF".getBytes(encoding));
				check(Native.getFileContent(path).isEmpty(), encoding + " BOM only");
				byte[] words = "\uFEFFΩ!".getBytes(encoding);
				Files.write(file, Arrays.copyOf(words, words.length - 1));
				check(Native.getFileContent(path).equals("Ω\uFFFD"), encoding + " trailing half-word");
			}
			String longText = "x".repeat(4094) + "😀" + sample.repeat(1024);
			check(Native.setFileContentUTF16(path, longText), "write multiple chunks");
			check(Arrays.equals(Files.readAllBytes(file), ("\uFEFF" + longText).getBytes(StandardCharsets.UTF_16LE)), "multi-chunk UTF-16LE bytes");

			String isolated = "a\uD83Db\uDE00c";
			check(Native.setFileContent(path, isolated), "write individual UTF-16 units");
			check(Native.getFileContent(path).equals(isolated), "individual UTF-16 units round trip");
			String binary = Native.toBinary(new Object[]{sample, isolated});
			check(Native.setFileContentUTF16(path, binary), "write serialized Flow value");
			check(Native.getFileContent(path).equals(binary), "preserve serialized Flow words");
			check(!Native.setFileContentUTF16(dir.toString(), binary), "write error");
			ByteArrayOutputStream bytes = new ByteArrayOutputStream();
			new DataOutputStream(bytes).writeUTF(sample); // Java modified UTF-8 with a two-byte length
			bytes.write(sample.getBytes(StandardCharsets.UTF_8));
			Files.write(file, Arrays.copyOfRange(bytes.toByteArray(), 2, bytes.size()));
			check(Native.getFileContent(path).equals(sample + sample), "legacy and standard UTF-8 together");

			Files.writeString(file, "café!", StandardCharsets.ISO_8859_1);
			check(Native.getFileContent(path).equals("caf\uFFFD!"), "replace undecodable text and keep the suffix");
		} finally {
			Files.deleteIfExists(file);
			Files.delete(dir);
		}
	}
}
