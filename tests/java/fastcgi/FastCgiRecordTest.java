package com.area9innovation.flow;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataOutputStream;
import java.io.File;
import java.io.IOException;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Scanner;
import java.util.concurrent.TimeUnit;

public final class FastCgiRecordTest {
    private static ByteArrayInputStream shortReads(byte[] bytes) {
        return new ByteArrayInputStream(bytes) {
            @Override public synchronized int read(byte[] target, int offset, int length) {
                return super.read(target, offset, Math.min(length, 7));
            }
        };
    }

    private static void roundTrip(byte[] source, int offset, int length) throws Exception {
        ByteArrayOutputStream wire = new ByteArrayOutputStream();
        FastCgiMessage.writeToOutput(source, offset, length, 1234, wire);
        ByteArrayInputStream input = shortReads(wire.toByteArray());
        ByteArrayOutputStream result = new ByteArrayOutputStream();
        while (input.available() > 0) {
            FastCgiMessage record = new FastCgiMessage(input);
            if (record.type != FastCgiMessage.STDOUT || record.requestId != 1234 || record.contentLength == 0) {
                throw new AssertionError("Unexpected output record");
            }
            result.write(record.content);
        }
        if (!Arrays.equals(Arrays.copyOfRange(source, offset, offset + length), result.toByteArray())) {
            throw new AssertionError("Wrong output slice: offset=" + offset + ", length=" + length);
        }
    }

    private static void writeParam(DataOutputStream params, String name, String value) throws IOException {
        // This fixture uses short ASCII CGI names and values.
        params.writeByte(name.length());
        params.writeByte(value.length());
        params.writeBytes(name);
        params.writeBytes(value);
    }

    private static void beginRequest(ByteArrayOutputStream input, boolean keepConnection) throws IOException {
        byte[] begin = {0, 1, (byte) (keepConnection ? 1 : 0), 0, 0, 0, 0, 0};
        new FastCgiMessage(FastCgiMessage.BEGIN_REQUEST, 1, begin).write(input);
    }

    private static void writeGet(ByteArrayOutputStream input, String path, boolean keepConnection) throws IOException {
        beginRequest(input, keepConnection);
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        DataOutputStream params = new DataOutputStream(bytes);
        writeParam(params, "REQUEST_METHOD", "GET");
        writeParam(params, "SCRIPT_NAME", path);
        if (path.equals("/large")) writeParam(params, "QUERY_STRING", "page=1");
        new FastCgiMessage((byte) FastCgiMessage.PARAMETERS, 1, bytes.toByteArray()).write(input);
        new FastCgiMessage((byte) FastCgiMessage.PARAMETERS, 1).write(input);
        new FastCgiMessage(FastCgiMessage.STDIN, 1).write(input);
    }

    private static void writeStream(ByteArrayOutputStream input, byte type, byte[] data, int splitAt) throws IOException {
        if (splitAt > 0) {
            new FastCgiMessage(type, 1, Arrays.copyOf(data, splitAt)).write(input);
            data = Arrays.copyOfRange(data, splitAt, data.length);
        }
        new FastCgiMessage(type, 1, data).write(input);
        new FastCgiMessage(type, 1).write(input);
    }

    private static void checkFragmentedPost() throws Exception {
        String text = "A cup of caf\u00e9";
        byte[] bodyBytes = text.getBytes(StandardCharsets.UTF_8);
        Map<String, String> params = new LinkedHashMap<>();
        params.put("SCRIPT_NAME", "/order");
        params.put("REQUEST_METHOD", "POST");
        params.put("CONTENT_LENGTH", Integer.toString(bodyBytes.length));
        params.put("QUERY_STRING", "blend=breakfast");
        ByteArrayOutputStream encoded = new ByteArrayOutputStream();
        DataOutputStream pairs = new DataOutputStream(encoded);
        for (Map.Entry<String, String> param : params.entrySet()) writeParam(pairs, param.getKey(), param.getValue());
        byte[] paramBytes = encoded.toByteArray();

        for (boolean fragmented : new boolean[] {false, true}) {
            ByteArrayOutputStream request = new ByteArrayOutputStream();
            beginRequest(request, false);
            // Split inside the final CGI value and between the two UTF-8 bytes of the final letter.
            writeStream(request, (byte) FastCgiMessage.PARAMETERS, paramBytes, fragmented ? paramBytes.length - 3 : 0);
            writeStream(request, FastCgiMessage.STDIN, bodyBytes, fragmented ? bodyBytes.length - 1 : 0);
            ByteArrayOutputStream response = new ByteArrayOutputStream();
            FastCgi.serveConnection(new ByteArrayInputStream(request.toByteArray()), response, 1024, 1024,
                    (path, method, query, body, props) -> {
                        Map<String, String> received = new HashMap<>();
                        for (Object prop : props) {
                            String[] pair = (String[]) prop;
                            received.put(pair[0], pair[1]);
                        }
                        if (!params.equals(received) || !path.equals("/order") || !method.equals("POST") ||
                                !query.equals("blend=breakfast") || !body.equals(text)) {
                            throw new AssertionError("Wrong POST callback arguments (fragmented=" + fragmented + ")");
                        }
                        return "received";
                    }, () -> { throw new AssertionError("Unexpected POST fallback"); });
            checkResponse(new ByteArrayInputStream(response.toByteArray()), "received");
        }
    }

    private static void checkResponse(ByteArrayInputStream output, String expected) throws IOException {
        ByteArrayOutputStream body = new ByteArrayOutputStream();
        while (true) {
            FastCgiMessage record = new FastCgiMessage(output);
            if (record.requestId != 1 || record.type != FastCgiMessage.STDOUT) {
                throw new AssertionError("Expected stdout");
            }
            if (record.contentLength == 0) break;
            body.write(record.content);
        }
        if (!Arrays.equals(body.toByteArray(), expected.getBytes())) throw new AssertionError("Response differs");
        FastCgiMessage end = new FastCgiMessage(output);
        if (end.type != FastCgiMessage.END_REQUEST || end.requestId != 1 || !Arrays.equals(end.content, new byte[8])) {
            throw new AssertionError("Expected request completion after empty stdout");
        }
    }

    private static void checkResponder() throws Exception {
        ByteArrayOutputStream requests = new ByteArrayOutputStream();
        writeGet(requests, "/large", true);
        writeGet(requests, "/fallback", true);
        writeGet(requests, "/ready", false);
        char[] letters = new char[65536];
        for (int i = 0; i < letters.length; i++) letters[i] = (char) ('a' + i % 26);
        String large = new String(letters);

        ByteArrayOutputStream responses = new ByteArrayOutputStream();
        ByteArrayOutputStream diagnostics = new ByteArrayOutputStream();
        PrintStream previous = System.err;
        try (PrintStream capture = new PrintStream(diagnostics)) {
            System.setErr(capture);
            FastCgi.serveConnection(shortReads(requests.toByteArray()), responses, 1024, 1024,
                    (path, method, query, body, props) -> {
                        if (!method.equals("GET") || !body.isEmpty()) throw new AssertionError("Wrong request");
                        if (path.equals("/large") && query.equals("page=1")) return large;
                        if (!query.isEmpty()) throw new AssertionError("Previous request parameters retained");
                        if (path.equals("/fallback")) {
                            throw new IllegalStateException("sample value", new IllegalArgumentException("sample cause value"));
                        }
                        return path;
                    }, () -> "fallback");
        } finally {
            System.setErr(previous);
        }
        String log = diagnostics.toString();
        if (!log.contains("FastCGI request callback failed: java.lang.IllegalStateException") ||
                !log.contains("Caused by: java.lang.IllegalArgumentException") || !log.contains("FastCgiRecordTest.java:") ||
                log.contains("sample value") || log.contains("sample cause value")) {
            throw new AssertionError("Expected exception types and locations without exception messages");
        }
        ByteArrayInputStream output = shortReads(responses.toByteArray());
        checkResponse(output, large);
        checkResponse(output, "fallback");
        checkResponse(output, "/ready");
        if (output.read() != -1) throw new AssertionError("Unexpected trailing records");
    }

    private static void checkStartupFailure(String port, String bodyLimit, String diagnostic) throws Exception {
        Process child = new ProcessBuilder(new File(System.getProperty("java.home"), "bin/java").getPath(),
                "-cp", System.getProperty("java.class.path"), "-Dflow.fastcgi.maxBodyBytes=" + bodyLimit,
                FastCgiRecordTest.class.getName(), port).redirectErrorStream(true).start();
        try {
            if (!child.waitFor(10, TimeUnit.SECONDS)) throw new AssertionError("Startup did not terminate");
            try (Scanner text = new Scanner(child.getInputStream()).useDelimiter("\\A")) {
                if (child.exitValue() == 0 || !text.hasNext() || !text.next().contains(diagnostic)) {
                    throw new AssertionError("Expected unsuccessful startup mentioning " + diagnostic);
                }
            }
        } finally {
            child.destroyForcibly();
        }
    }

    public static void main(String[] args) throws Exception {
        if (args.length == 1) {
            FastCgi.runFastCGIServer(Integer.parseInt(args[0]), (p, m, q, b, h) -> "ok", () -> "error");
            return;
        }
        checkStartupFailure("-1", "1024", "port");
        checkStartupFailure("0", "0", "flow.fastcgi.maxBodyBytes must be a positive integer");
        checkResponder();
        checkFragmentedPost();
        byte[] source = new byte[65538];
        for (int i = 0; i < source.length; i++) source[i] = (byte) i;
        roundTrip(Arrays.copyOf(source, 65535), 0, 65535);
        roundTrip(source, 1, 65534);
        roundTrip(source, 2, 65536);
        roundTrip(source, 0, 0);

        ByteArrayInputStream padding = shortReads(source);
        FastCgiMessage.skip(17, padding);
        if (padding.read() != 17) throw new AssertionError("Wrong position after padding");
    }
}
