// SPDX-License-Identifier: GPL-3.0-or-later
package org.mmga.codec;

import java.nio.ByteBuffer;

final class P010Frame {
    static final class Plane {
        private final ByteBuffer bytes;
        private final int rowStride;
        private final int pixelStride;

        Plane(ByteBuffer bytes, int rowStride, int pixelStride) {
            this.bytes = bytes;
            this.rowStride = rowStride;
            this.pixelStride = pixelStride;
        }

        void checkBounds(int x, int y, int width, int height, int expectedPixelStride) {
            long rowEnd = ((long) x + width - 1) * pixelStride + 2;
            long end = bytes.position() + ((long) y + height - 1) * rowStride + rowEnd;
            if (pixelStride != expectedPixelStride || rowEnd > rowStride || end > bytes.limit()) {
                throw new IllegalArgumentException("P010 plane bounds or strides are invalid");
            }
        }

        void copySample(int x, int y, byte[] output, int offset) {
            int start = bytes.position() + y * rowStride + x * pixelStride;
            output[offset] = bytes.get(start);
            output[offset + 1] = bytes.get(start + 1);
        }
    }

    static void pack(Plane y, Plane u, Plane v, int left, int top, int width, int height,
            byte[] output) {
        if (left < 0 || top < 0 || width <= 0 || height <= 0
                || ((left | top | width | height) & 1) != 0
                || output.length != (long) width * height * 3 || u.rowStride != v.rowStride) {
            throw new IllegalArgumentException("invalid P010 crop or frame geometry");
        }
        y.checkBounds(left, top, width, height, 2);
        u.checkBounds(left / 2, top / 2, width / 2, height / 2, 4);
        v.checkBounds(left / 2, top / 2, width / 2, height / 2, 4);

        int offset = 0;
        for (int row = top; row < top + height; row++) {
            for (int column = left; column < left + width; column++) {
                y.copySample(column, row, output, offset);
                offset += 2;
            }
        }
        for (int row = top / 2; row < (top + height) / 2; row++) {
            for (int column = left / 2; column < (left + width) / 2; column++) {
                u.copySample(column, row, output, offset);
                v.copySample(column, row, output, offset + 2);
                offset += 4;
            }
        }
    }
}
