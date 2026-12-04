package com.area9innovation.flow;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.util.Arrays;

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

    public static void main(String[] args) throws Exception {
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
