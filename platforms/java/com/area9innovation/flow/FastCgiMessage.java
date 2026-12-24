package com.area9innovation.flow;

import java.io.*;

public final class FastCgiMessage {
    public static final byte VERSION = 1;
    public static final int HEADER_LENGTH = 8;
    public static final int END_REQUEST_BODY_LENGTH = 8;

    public static final byte BEGIN_REQUEST = 1;
    public static final byte ABORT_REQUEST = 2;
    public static final byte END_REQUEST = 3;
    public static final int PARAMETERS = 4;
    public static final byte STDIN = 5;
    public static final byte STDOUT = 6;
    public static final byte GET_VALUES = 9;
    public static final byte GET_VALUES_RESULT = 10;
    public static final byte UNKNOWN_TYPE = 11;

    public byte type;
    public int requestId;
    public int contentLength;
    public byte[] content;

    public FastCgiMessage(InputStream input) throws IOException {
        byte[] header = new byte[HEADER_LENGTH];
        readFully(header, input);
        if (header[0] != VERSION) {
            throw new IOException("Invalid version");
        }
        type = header[1];
        requestId = ((header[2] & 0xff) << 8) | (header[3] & 0xff);
        contentLength = ((header[4] & 0xff) << 8) | (header[5] & 0xff);
        if (contentLength > 0) {
            content = new byte[contentLength];
            readFully(content, input);
        }
        skip(header[6] & 0xff, input);
    }

    public FastCgiMessage(byte type, int requestId, byte content) {
        this(type, requestId);
        byte[] contentBytes = new byte[END_REQUEST_BODY_LENGTH];
        contentBytes[4] = content;
        setContent(contentBytes);
    }

    public FastCgiMessage(byte type, int requestId, byte[] content) {
        this(type, requestId);
        setContent(content);
    }

    public FastCgiMessage(byte type, int requestId) {
        this.type = type;
        this.requestId = requestId;
        setContent(null);
    }

    public static void readFully(byte[] content, InputStream input) throws IOException {
        new DataInputStream(input).readFully(content);
    }

    public static void skip(int len, InputStream input) throws IOException {
        if (len > 0) {
            DataInputStream data = new DataInputStream(input);
            byte[] padding = new byte[Math.min(len, 255)];
            while (len > 0) {
                int chunk = Math.min(len, padding.length);
                data.readFully(padding, 0, chunk);
                len -= chunk;
            }
        }
    }

    static void writeToOutput(byte[] buffer, int offset, int length, int requestId, OutputStream outputStream) throws IOException {
        for (int offs = offset, len = Math.min(length, 0xffff);
             len != 0 && offs + len <= offset + length;
             offs += len, len = Math.min(offset + length - offs, 0xffff)) {
            byte[] content;
            if (offs == 0 && len == buffer.length) {
                content = buffer;
            } else {
                content = new byte[len];
                System.arraycopy(buffer, offs, content, 0, len);
            }
            FastCgiMessage message = new FastCgiMessage(STDOUT, requestId);
            message.setContent(content);
            message.write(outputStream);
        }
    }

    public void setContent(byte[] newContent) {
        contentLength = newContent == null ? 0 : newContent.length;
        content = contentLength == 0 ? null : newContent;
    }

    public void write(OutputStream output) throws IOException {
        if (requestId < 0 || requestId > 0xffff || contentLength > 0xffff ||
                contentLength != (content == null ? 0 : content.length)) {
            throw new IOException("Invalid FastCGI record size or request ID");
        }
        byte[] header = new byte[HEADER_LENGTH];
        header[0] = VERSION;
        header[1] = type;
        header[2] = (byte) ((requestId >> 8) & 0xff);
        header[3] = (byte) (requestId & 0xff);
        header[4] = (byte) ((contentLength >> 8) & 0xff);
        header[5] = (byte) (contentLength & 0xff);
        output.write(header);
        if (content != null) {
            output.write(content);
        }
    }
}
