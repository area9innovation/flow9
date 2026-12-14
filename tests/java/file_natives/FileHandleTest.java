import com.area9innovation.flow.FlowFileSystem;
import com.area9innovation.flow.FlowRuntime;
import com.area9innovation.flow.HttpSupport;
import java.io.File;
import java.nio.file.InvalidPathException;
import java.util.concurrent.atomic.AtomicInteger;

// Flow's accessor returns an absolute name. File identity and the callback registry are Java-only.
public class FileHandleTest {
	public static void main(String[] args) {
		File target = new File("relative.txt");
		AtomicInteger completed = new AtomicInteger();
		FlowFileSystem.makeFileByBlobUrl(args[0], target.getPath(), file -> {
			if (!target.equals(file)) throw new AssertionError("changed the requested pathname");
			completed.incrementAndGet();
			return null;
		}, message -> { throw new AssertionError(message); });
		if (completed.get() != 1) throw new AssertionError("missing file handle");

		File failed = FlowFileSystem.createTempFile("report.txt", ""); // java.io.tmpdir is unavailable
		if (!failed.getName().equals("report.txt")) throw new AssertionError("missing basename");
		for (File file : new File[]{failed, failed.getAbsoluteFile()}) {
			if (file.exists() || !FlowFileSystem.fileName(file).isEmpty()) throw new AssertionError("usable filename");
			try {
				file.toPath();
				throw new AssertionError("usable NIO path");
			} catch (InvalidPathException expected) { }
			checkUploadRejected(file);
		}
		checkUploadRejected(new File("note\u007f.txt"));
		System.out.println("Java File handle checks passed");
	}

	private static void checkUploadRejected(File file) {
		AtomicInteger errors = new AtomicInteger();
		HttpSupport.uploadNativeFile(file, "unused", new Object[0], new Object[0],
			() -> { throw new AssertionError("started upload"); }, value -> { throw new AssertionError("uploaded"); },
			message -> { errors.incrementAndGet(); return null; }, (sent, total) -> { throw new AssertionError("sent bytes"); });
		FlowRuntime.getCallbacks().execute();
		if (errors.get() != 1 || !FlowRuntime.getCallbacks().isEmpty()) throw new AssertionError("upload callback");
	}
}
