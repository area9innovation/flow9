package com.area9innovation.flow;

import java.io.*;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.nio.ByteBuffer;
import java.nio.charset.Charset;
import java.nio.charset.StandardCharsets;
import java.util.Collections;
import java.util.HashMap;
import java.util.IdentityHashMap;
import java.util.Map;
import java.util.Set;

public final class FastCgi extends NativeHost {
    public static final byte REQUEST_COMPLETE = 0;
    public static final byte NO_MULTIPLEX_CONNECTION = 1;
    private static final byte UNKNOWN_ROLE = 3;
    private static final int FCGI_KEEP_CONN = 1;
    private static final int FCGI_RESPONDER = 1;

    public static Object runFastCGIServer(int port, Func5<String, String, String, String, String, Object[]> callback, Func0<String> onError) {
        try (ServerSocket listener = new ServerSocket()) {
            int maxParams = positiveSetting("maxParamsBytes", 256 * 1024);
            int maxBody = positiveSetting("maxBodyBytes", 0);
            int readTimeout = positiveSetting("readTimeoutMillis", 0);
            String address = System.getProperty("flow.fastcgi.bindAddress");
            listener.bind(address == null ? new InetSocketAddress(port) : new InetSocketAddress(address, port));
            System.out.println("FastCGI server started " + listener);
            while (true) {
                Socket accepted = listener.accept();
                try (Socket socket = accepted) {
                    socket.setSoTimeout(readTimeout);
                    serveConnection(new BufferedInputStream(socket.getInputStream()), socket.getOutputStream(),
                            maxParams, maxBody, callback, onError);
                } catch (EOFException | SocketTimeoutException e) {
                    // The proxy closed the connection or left it idle.
                } catch (IOException e) {
                    System.err.println("FastCGI connection closed: " + e.getMessage());
                } catch (RuntimeException e) {
                    reportFailure("FastCGI connection closed", e);
                }
            }
        } catch (IOException e) {
            throw new UncheckedIOException("FastCGI listener failed", e);
        }
    }

    private static int positiveSetting(String name, int defaultValue) {
        String key = "flow.fastcgi." + name;
        String value = System.getProperty(key);
        if (value == null) return defaultValue;
        try {
            int parsed = Integer.parseInt(value);
            if (parsed > 0) return parsed;
        } catch (NumberFormatException ignored) {
        }
        throw new IllegalArgumentException(key + " must be a positive integer");
    }

    private static void serveConnection(InputStream input, OutputStream output, int maxParams, int maxBody,
            Func5<String, String, String, String, String, Object[]> callback, Func0<String> onError) throws IOException {
        Request request = null;
        while (true) {
            FastCgiMessage record = new FastCgiMessage(input);
            if (record.requestId == 0) {
                handleManagementRecord(record, output);
                continue;
            }
            if (record.type == FastCgiMessage.BEGIN_REQUEST) {
                if (record.contentLength != 8 || (request != null && request.id == record.requestId)) {
                    throw new IOException("Invalid FastCGI request start");
                }
                if (request != null) {
                    endRequest(record.requestId, NO_MULTIPLEX_CONNECTION, output);
                    continue;
                }
                boolean keepConnection = (record.content[2] & FCGI_KEEP_CONN) != 0;
                int role = ((record.content[0] & 0xff) << 8) | (record.content[1] & 0xff);
                if (role != FCGI_RESPONDER) {
                    endRequest(record.requestId, UNKNOWN_ROLE, output);
                    if (!keepConnection) return;
                } else {
                    request = new Request(record.requestId, keepConnection);
                }
                continue;
            }

            // Application records for inactive IDs are ignored (FastCGI 1.0, section 3.3).
            if (request == null || record.requestId != request.id) continue;
            if (!request.consume(record, maxParams, maxBody)) continue;

            if (record.type == FastCgiMessage.STDIN) {
                byte[] response = request.respond(callback, onError).getBytes();
                FastCgiMessage.writeToOutput(response, 0, response.length, request.id, output);
                new FastCgiMessage(FastCgiMessage.STDOUT, request.id).write(output);
            }
            endRequest(request.id, REQUEST_COMPLETE, output);
            if (!request.keepConnection) return;
            request = null;
        }
    }

    private static void endRequest(int id, byte status, OutputStream output) throws IOException {
        new FastCgiMessage(FastCgiMessage.END_REQUEST, id, status).write(output);
        output.flush();
    }

    static final class Request {
        private final int id;
        private final boolean keepConnection;
        private final ByteArrayOutputStream stream = new ByteArrayOutputStream();
        private Map<String, String> params; // Set once the parameter stream has ended.

        Request(int id, boolean keepConnection) {
            this.id = id;
            this.keepConnection = keepConnection;
        }

        // Returns true on the end of stdin or an abort, when the request can be completed.
        boolean consume(FastCgiMessage record, int maxParams, int maxBody) throws IOException {
            if (record.type == FastCgiMessage.ABORT_REQUEST && record.contentLength == 0) return true;
            boolean readingParams = params == null;
            if (record.type != (readingParams ? FastCgiMessage.PARAMETERS : FastCgiMessage.STDIN)) {
                throw new IOException("Unexpected FastCGI stream");
            }
            if (record.contentLength == 0) {
                if (!readingParams) return true;
                params = decodeParams(stream.toByteArray(), Charset.defaultCharset());
                stream.reset();
            } else {
                int limit = readingParams ? maxParams : maxBody;
                if (limit > 0 && record.contentLength > limit - stream.size()) {
                    throw new IOException("FastCGI input exceeds configured limit");
                }
                stream.write(record.content, 0, record.contentLength);
            }
            return false;
        }

        String respond(Func5<String, String, String, String, String, Object[]> callback, Func0<String> onError) throws IOException {
            String[][] props = new String[params.size()][];
            int index = 0;
            for (Map.Entry<String, String> param : params.entrySet()) {
                props[index++] = new String[] {param.getKey(), param.getValue()};
            }
            try {
                return callback.invoke(params.getOrDefault("SCRIPT_NAME", ""), params.getOrDefault("REQUEST_METHOD", ""),
                        params.getOrDefault("QUERY_STRING", ""), stream.toString("UTF-8"), props);
            } catch (RuntimeException e) {
                reportFailure("FastCGI request callback failed", e);
                return onError.invoke();
            }
        }
    }

    private static void reportFailure(String context, RuntimeException failure) {
        // Exception messages can contain request data. Only report types and stack locations.
        Set<Throwable> seen = Collections.newSetFromMap(new IdentityHashMap<Throwable, Boolean>());
        for (Throwable cause = failure; cause != null && seen.add(cause); cause = cause.getCause()) {
            System.err.println(context + ": " + cause.getClass().getName());
            for (StackTraceElement frame : cause.getStackTrace()) {
                System.err.println("\tat " + frame);
            }
            context = "Caused by";
        }
    }

    private static Map<String, String> decodeParams(byte[] bytes, Charset charset) throws IOException {
        Map<String, String> params = new HashMap<>();
        ByteBuffer input = ByteBuffer.wrap(bytes);
        while (input.hasRemaining()) {
            int nameLength = readLength(input);
            int valueLength = readLength(input);
            if (nameLength > input.remaining() || valueLength > input.remaining() - nameLength) {
                throw new IOException("Incomplete FastCGI parameter");
            }
            int offset = input.position();
            String name = new String(bytes, offset, nameLength, charset);
            String value = new String(bytes, offset + nameLength, valueLength, charset);
            params.put(name, value);
            input.position(offset + nameLength + valueLength);
        }
        return params;
    }

    private static int readLength(ByteBuffer input) throws IOException {
        if (!input.hasRemaining()) throw new IOException("Missing FastCGI parameter length");
        if (input.get(input.position()) >= 0) return input.get();
        if (input.remaining() < 4) throw new IOException("Incomplete FastCGI parameter length");
        return input.getInt() & 0x7fffffff;
    }

    private static void handleManagementRecord(FastCgiMessage record, OutputStream output) throws IOException {
        if (record.type == FastCgiMessage.GET_VALUES) {
            ByteArrayOutputStream result = new ByteArrayOutputStream();
            if (record.contentLength > 0) {
                for (String name : decodeParams(record.content, StandardCharsets.US_ASCII).keySet()) {
                    int value;
                    switch (name) {
                        case "FCGI_MAX_CONNS":
                        case "FCGI_MAX_REQS": value = '1'; break;
                        case "FCGI_MPXS_CONNS": value = '0'; break;
                        default: continue;
                    }
                    result.write(name.length());
                    result.write(1);
                    result.write(name.getBytes(StandardCharsets.US_ASCII));
                    result.write(value);
                }
            }
            new FastCgiMessage(FastCgiMessage.GET_VALUES_RESULT, 0, result.toByteArray()).write(output);
        } else if (record.type >= FastCgiMessage.BEGIN_REQUEST && record.type <= FastCgiMessage.UNKNOWN_TYPE) {
            throw new IOException("Unexpected FastCGI management record");
        } else {
            byte[] body = new byte[8];
            body[0] = record.type;
            new FastCgiMessage(FastCgiMessage.UNKNOWN_TYPE, 0, body).write(output);
        }
        output.flush();
    }
}
