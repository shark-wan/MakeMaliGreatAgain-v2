// SPDX-License-Identifier: GPL-3.0-or-later
package org.mmga.codec;

import android.graphics.ImageFormat;
import android.graphics.Rect;
import android.media.Image;
import android.media.MediaCodec;
import android.media.MediaCodecInfo;
import android.media.MediaCodecInfo.CodecCapabilities;
import android.media.MediaCodecInfo.CodecProfileLevel;
import android.media.MediaCodecList;
import android.media.MediaExtractor;
import android.media.MediaFormat;
import android.os.Looper;
import android.os.SystemClock;

import java.io.BufferedOutputStream;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.nio.ByteBuffer;
import java.util.Arrays;

public final class MediaCodecP010Probe {
    private static final int WIDTH = 128;
    private static final int HEIGHT = 128;
    private static final int FRAMES = 30;
    private static final long DEQUEUE_US = 10_000;
    private static final long DECODE_MS = 18_000;

    private static MediaCodecInfo findDecoder(String mime, String name, int profile) {
        MediaCodecInfo selected = null;
        for (MediaCodecInfo info : new MediaCodecList(MediaCodecList.ALL_CODECS).getCodecInfos()) {
            if (info.isEncoder() || !Arrays.asList(info.getSupportedTypes()).contains(mime)) {
                continue;
            }
            CodecCapabilities caps = info.getCapabilitiesForType(mime);
            boolean profileListed = false;
            for (CodecProfileLevel supported : caps.profileLevels) {
                if (supported.profile == profile) {
                    profileListed = true;
                    break;
                }
            }
            boolean p010Listed = false;
            for (int color : caps.colorFormats) {
                if (color == CodecCapabilities.COLOR_FormatYUVP010) {
                    p010Listed = true;
                    break;
                }
            }
            System.out.printf("decoder=%s hardware=%s vendor=%s alias=%s profile_listed=%s "
                            + "p010_listed=%s colors=%s%n", info.getName(),
                    info.isHardwareAccelerated(), info.isVendor(), info.isAlias(),
                    profileListed, p010Listed, Arrays.toString(caps.colorFormats));
            if (name.equals(info.getName()) && info.isHardwareAccelerated() && info.isVendor()) {
                selected = info;
            }
        }
        return selected;
    }

    private static int requiredProfile(String mime) {
        switch (mime) {
            case MediaFormat.MIMETYPE_VIDEO_HEVC:
                return CodecProfileLevel.HEVCProfileMain10;
            case MediaFormat.MIMETYPE_VIDEO_VP9:
                return CodecProfileLevel.VP9Profile2;
            case MediaFormat.MIMETYPE_VIDEO_AV1:
                return CodecProfileLevel.AV1ProfileMain10;
            default:
                throw new IllegalArgumentException("unsupported probe MIME " + mime);
        }
    }

    private static MediaFormat selectVideo(MediaExtractor extractor, String mime) {
        int video = -1;
        for (int i = 0; i < extractor.getTrackCount(); i++) {
            String trackMime = extractor.getTrackFormat(i).getString(MediaFormat.KEY_MIME);
            if (trackMime != null && trackMime.startsWith("video/")) {
                if (video >= 0 || !mime.equals(trackMime)) {
                    throw new IllegalArgumentException("fixture has unexpected video tracks");
                }
                video = i;
            }
        }
        if (video < 0) {
            throw new IllegalArgumentException("fixture has no " + mime + " track");
        }
        extractor.selectTrack(video);
        MediaFormat format = extractor.getTrackFormat(video);
        if (format.getInteger(MediaFormat.KEY_WIDTH) != WIDTH
                || format.getInteger(MediaFormat.KEY_HEIGHT) != HEIGHT) {
            throw new IllegalArgumentException("fixture must be 128x128");
        }
        return format;
    }

    private static String copyImage(MediaCodec codec, int slot, byte[] frame, OutputStream output)
            throws IOException {
        Image acquired;
        try {
            acquired = codec.getOutputImage(slot);
        } catch (UnsupportedOperationException | IllegalArgumentException unsupported) {
            System.out.printf("image_unavailable=%s%n", unsupported);
            acquired = null;
        }
        if (acquired == null) {
            ByteBuffer buffer = codec.getOutputBuffer(slot);
            System.out.printf("image=null raw_bytes=%d slot_format=%s%n",
                    buffer == null ? -1 : buffer.remaining(), codec.getOutputFormat(slot));
            return "raw-or-unavailable";
        }
        try (Image image = acquired) {
            int format = image.getFormat();
            Rect crop = image.getCropRect();
            Image.Plane[] planes = image.getPlanes();
            System.out.printf("image=format=%d size=%dx%d crop=%s planes=%d%n",
                    format, image.getWidth(), image.getHeight(), crop, planes.length);
            for (int i = 0; i < planes.length; i++) {
                ByteBuffer bytes = planes[i].getBuffer();
                System.out.printf("plane=%d row_stride=%d pixel_stride=%d position=%d limit=%d%n",
                        i, planes[i].getRowStride(), planes[i].getPixelStride(),
                        bytes.position(), bytes.limit());
            }
            if (format == ImageFormat.YUV_420_888 || format == ImageFormat.NV21
                    || format == ImageFormat.YV12) {
                return "8-bit";
            }
            if (format != ImageFormat.YCBCR_P010) {
                return "unknown-format";
            }
            if (planes.length != 3 || crop.width() != WIDTH || crop.height() != HEIGHT
                    || crop.right > image.getWidth() || crop.bottom > image.getHeight()) {
                return "unsupported-p010-geometry";
            }
            try {
                P010Frame.pack(plane(planes[0]), plane(planes[1]), plane(planes[2]),
                        crop.left, crop.top, WIDTH, HEIGHT, frame);
            } catch (IllegalArgumentException invalid) {
                System.out.printf("p010_geometry_error=%s%n", invalid);
                return "unsupported-p010-geometry";
            }
            output.write(frame);
            return "p010";
        }
    }

    private static P010Frame.Plane plane(Image.Plane plane) {
        return new P010Frame.Plane(plane.getBuffer(), plane.getRowStride(), plane.getPixelStride());
    }

    private static void decode(MediaCodec codec, MediaExtractor source, OutputStream output)
            throws IOException {
        MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
        byte[] frame = new byte[WIDTH * HEIGHT * 3];
        int submitted = 0;
        int decoded = 0;
        boolean inputEos = false;
        long deadline = SystemClock.elapsedRealtime() + DECODE_MS;
        while (SystemClock.elapsedRealtime() < deadline) {
            if (!inputEos) {
                int input = codec.dequeueInputBuffer(DEQUEUE_US);
                if (input >= 0) {
                    ByteBuffer data = codec.getInputBuffer(input);
                    if (data == null) {
                        throw new IOException("decoder returned no input buffer");
                    }
                    int size = source.readSampleData(data, 0);
                    if (size < 0) {
                        codec.queueInputBuffer(input, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM);
                        inputEos = true;
                    } else {
                        long pts = source.getSampleTime();
                        if (++submitted > FRAMES || pts < 0 || size == 0 || size > data.capacity()) {
                            throw new IOException("invalid input sample count, PTS or size");
                        }
                        codec.queueInputBuffer(input, 0, size, pts, 0);
                        System.out.printf("sample=input index=%d pts_us=%d bytes=%d%n",
                                submitted, pts, size);
                        source.advance();
                    }
                }
            }

            int slot = codec.dequeueOutputBuffer(info, DEQUEUE_US);
            if (slot == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                System.out.printf("output_format=%s%n", codec.getOutputFormat());
            } else if (slot >= 0) {
                boolean outputEos = (info.flags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0;
                try {
                    if (info.size > 0 && (info.flags & MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0) {
                        if (++decoded > FRAMES) {
                            throw new IOException("decoder returned too many frames");
                        }
                        String layout = copyImage(codec, slot, frame, output);
                        System.out.printf("sample=output index=%d pts_us=%d layout=%s bytes=%d flags=%d%n",
                                decoded, info.presentationTimeUs, layout, info.size, info.flags);
                    }
                } finally {
                    codec.releaseOutputBuffer(slot, false);
                }
                if (outputEos) {
                    if (!inputEos || submitted != FRAMES || decoded != FRAMES) {
                        throw new IOException("premature EOS: input=" + submitted + " output=" + decoded);
                    }
                    return;
                }
            }
        }
        throw new IOException("decoder timed out: input=" + submitted + " output=" + decoded);
    }

    private static int run(String fixture, String mime, String name, String request, String result)
            throws IOException {
        int profile = requiredProfile(mime);
        if (!name.startsWith("c2.mtk.") || !name.endsWith(".decoder")
                || !(request.equals("p010") || request.equals("default"))) {
            throw new IllegalArgumentException("expected a MediaTek C2 decoder and p010/default");
        }
        System.out.printf("request=%s mime=%s component=%s profile=%d%n", request, mime, name, profile);
        if (findDecoder(mime, name, profile) == null) {
            System.out.println("P010_PROBE_RESULT=unsupported-decoder");
            return 2;
        }

        MediaExtractor source = new MediaExtractor();
        try {
            try (FileInputStream input = new FileInputStream(fixture)) {
                source.setDataSource(input.getFD());
            }
            MediaFormat format = selectVideo(source, mime);
            System.out.printf("source_format=%s%n", format);
            format.setInteger(MediaFormat.KEY_PROFILE, profile);
            if (request.equals("p010")) {
                format.setInteger(MediaFormat.KEY_COLOR_FORMAT, CodecCapabilities.COLOR_FormatYUVP010);
            }
            MediaCodec codec = MediaCodec.createByCodecName(name);
            try {
                System.out.printf("selected_decoder=%s hardware=%s%n",
                        codec.getName(), codec.getCodecInfo().isHardwareAccelerated());
                try {
                    codec.configure(format, null, null, 0);
                } catch (IllegalArgumentException rejected) {
                    System.out.printf("configure_rejected=%s%nP010_PROBE_RESULT=unsupported-config%n",
                            rejected);
                    return 2;
                }
                System.out.printf("configured_format=%s%n", codec.getOutputFormat());
                codec.start();
                try (OutputStream output = new BufferedOutputStream(new FileOutputStream(result))) {
                    decode(codec, source, output);
                }
            } finally {
                codec.release();
            }
        } finally {
            source.release();
        }
        System.out.printf("P010_PROBE_RESULT=complete frames=%d eos=1%n", FRAMES);
        return 0;
    }

    public static void main(String[] args) {
        if (args.length != 5) {
            System.err.println("expected FIXTURE MIME DECODER p010|default OUTPUT");
            System.exit(64);
        }
        try {
            if (Looper.myLooper() == null) {
                Looper.prepare();
            }
            int status = run(args[0], args[1], args[2], args[3], args[4]);
            System.exit(status);
        } catch (Exception error) {
            error.printStackTrace(System.err);
            System.out.println("P010_PROBE_RESULT=error");
            System.exit(1);
        }
    }
}
