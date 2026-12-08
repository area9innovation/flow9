package com.area9innovation.flow;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;

// Native host for the offline build of fcgi.flow. Pass both layouts to the real Flow callback.
public final class FcgiParameterLayouts {
    private static final byte PARAMS = FastCgiMessage.PARAMETERS;

    private static void addAsciiPair(ByteArrayOutputStream stream, String name, String value) {
        stream.write(name.length());
        stream.write(value.length());
        stream.writeBytes(name.getBytes(StandardCharsets.US_ASCII));
        stream.writeBytes(value.getBytes(StandardCharsets.US_ASCII));
    }

    private static String receipt(Func5<String, String, String, String, String, Object[]> callback,
            Func0<String> onError, byte[]... chunks) throws IOException {
        FastCgi.Request request = new FastCgi.Request(1, false);
        for (byte[] chunk : chunks) {
            request.consume(new FastCgiMessage(PARAMS, 1, chunk), 512, 0);
        }
        request.consume(new FastCgiMessage(PARAMS, 1), 512, 0);
        request.consume(new FastCgiMessage(FastCgiMessage.STDIN, 1), 512, 0);
        return request.respond(callback, onError);
    }

    public static Object runFastCGIServer(int port, Func5<String, String, String, String, String, Object[]> callback,
            Func0<String> onError) {
        ByteArrayOutputStream stream = new ByteArrayOutputStream();
        addAsciiPair(stream, "REQUEST_METHOD", "GET");
        addAsciiPair(stream, "QUERY_STRING", "page=1");
        int split = stream.size() - "=1".length();
        addAsciiPair(stream, "SCRIPT_NAME", "/receipt");
        addAsciiPair(stream, "CONTENT_LENGTH", "0");
        byte[] bytes = stream.toByteArray();

        try {
            String expected = new String(System.in.readAllBytes(), StandardCharsets.US_ASCII);
            if (!expected.equals(receipt(callback, onError, bytes))) {
                throw new AssertionError("Single-record receipt differs from cgi-fcgi");
            }
            byte[] first = Arrays.copyOf(bytes, split);
            byte[] second = Arrays.copyOfRange(bytes, split, bytes.length);
            if (!expected.equals(receipt(callback, onError, first, second))) {
                throw new AssertionError("Multi-record receipt differs from cgi-fcgi");
            }
        } catch (IOException e) {
            throw new UncheckedIOException(e);
        }
        return Native.quit(0);
    }
}
