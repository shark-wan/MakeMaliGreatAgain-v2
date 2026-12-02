// SPDX-License-Identifier: GPL-3.0-or-later
package org.mmga.codec;

import android.hardware.HardwareBuffer;
import android.media.MediaCodec;
import android.media.MediaExtractor;
import android.media.MediaFormat;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.Looper;

import java.io.FileInputStream;
import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashSet;
import java.util.Set;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;

public final class BlockModelProbe extends MediaCodec.Callback {
    private final LinkedBlockingQueue<Runnable> events = new LinkedBlockingQueue<>();
    private final Set<Long> pendingPts = new HashSet<>();
    private final MediaExtractor extractor;
    private final String[] codecNames;
    private final int expectedFrames;
    private final boolean retainYv12;
    private final boolean requireFullCrop;
    private int submitted;
    private int inspected;
    private boolean inputEos;
    private boolean outputEos;

    private BlockModelProbe(MediaExtractor extractor, String codecName, int expectedFrames, boolean retainYv12) {
        this.extractor = extractor;
        this.codecNames = new String[] {codecName};
        this.expectedFrames = expectedFrames;
        this.retainYv12 = retainYv12;
        this.requireFullCrop = "1".equals(System.getenv("MMGA_BLOCK_YV12_REQUIRE_FULL_CROP"));
    }

    private static native boolean startMapperWorker(String executable, int frames, String reference);
    private static native boolean inspectBuffer(HardwareBuffer buffer);
    private static native boolean inspectFullBuffer(HardwareBuffer buffer);
    private static native boolean checkRetainedBuffers(boolean codecReleased);
    private static native boolean stopMapperWorker(boolean complete);

    @Override
    public void onInputBufferAvailable(MediaCodec codec, int index) {
        events.add(() -> queueInput(codec, index));
    }

    @Override
    public void onOutputBufferAvailable(MediaCodec codec, int index, MediaCodec.BufferInfo info) {
        int size = info.size;
        long pts = info.presentationTimeUs;
        int flags = info.flags;
        events.add(() -> inspectOutput(codec, index, size, pts, flags));
    }

    @Override
    public void onOutputFormatChanged(MediaCodec codec, MediaFormat format) {
        events.add(() -> System.out.println("output_format=" + format));
    }

    @Override
    public void onError(MediaCodec codec, MediaCodec.CodecException failure) {
        events.add(() -> {
            throw failure;
        });
    }

    private void queueInput(MediaCodec codec, int index) {
        if (inputEos) {
            return;
        }
        long sampleSize = extractor.getSampleSize();
        if (sampleSize <= 0 || sampleSize > 1024 * 1024 || submitted >= expectedFrames) {
            throw new IllegalStateException("unexpected sample size or frame count");
        }
        int size = (int) sampleSize;
        long pts = extractor.getSampleTime();
        MediaCodec.LinearBlock block = MediaCodec.LinearBlock.obtain(size, codecNames);
        if (block == null) {
            throw new IllegalStateException("LinearBlock.obtain returned null");
        }
        try {
            ByteBuffer input = block.map();
            if (extractor.readSampleData(input, 0) != size || pts < 0 || !pendingPts.add(pts)) {
                throw new IllegalStateException("unexpected AVC sample at PTS " + pts);
            }
            inputEos = !extractor.advance();
            if (inputEos != (submitted + 1 == expectedFrames)) {
                throw new IllegalStateException("fixture does not contain " + expectedFrames + " samples");
            }
            int flags = inputEos ? MediaCodec.BUFFER_FLAG_END_OF_STREAM : 0;
            codec.getQueueRequest(index).setLinearBlock(block, 0, size)
                    .setPresentationTimeUs(pts).setFlags(flags).queue();
        } finally {
            block.recycle();
        }
        submitted++;
        if (retainYv12) {
            System.out.printf("input_submitted frame=%d pts_us=%d%n", submitted, pts);
        }
    }

    private void inspectOutput(MediaCodec codec, int index, int size, long pts, int flags) {
        if (size > 0) {
            MediaCodec.OutputFrame frame = codec.getOutputFrame(index);
            HardwareBuffer buffer;
            try {
                buffer = frame.getHardwareBuffer();
            } catch (IllegalStateException failure) {
                MediaCodec.LinearBlock linear = frame.getLinearBlock();
                if (linear != null) {
                    linear.recycle();
                }
                throw new IllegalStateException("decoder returned a LinearBlock", failure);
            }
            try (HardwareBuffer output = buffer) {
                if (output == null || frame.getPresentationTimeUs() != pts ||
                        !pendingPts.remove(pts)) {
                    throw new IllegalStateException("missing HardwareBuffer or unexpected PTS " + pts);
                }
                System.out.printf("frame=%d pts_us=%d flags=0x%x slot=%d%n", inspected + 1, pts, flags, index);
                if (requireFullCrop) {
                    verifyFullCrop(frame.getFormat(), output);
                }
                boolean accepted = requireFullCrop ? inspectFullBuffer(output) : inspectBuffer(output);
                if (!accepted) {
                    throw new IllegalStateException("mapper inspection failed at PTS " + pts);
                }
                inspected++;
            }
        }
        // The caller tears down the codec after any failed inspection.
        codec.releaseOutputBuffer(index, false);
        if ((retainYv12 || requireFullCrop) && size > 0) {
            System.out.printf("slot_released frame=%d slot=%d%n", inspected, index);
        }
        outputEos = (flags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0;
    }

    private void verifyFullCrop(MediaFormat format, HardwareBuffer buffer) {
        if (format == null) {
            throw new IllegalStateException("missing per-frame output format for PRIME2");
        }
        int width = format.getInteger(MediaFormat.KEY_WIDTH, -1);
        int height = format.getInteger(MediaFormat.KEY_HEIGHT, -1);
        int left = format.getInteger(MediaFormat.KEY_CROP_LEFT, -1);
        int top = format.getInteger(MediaFormat.KEY_CROP_TOP, -1);
        int right = format.getInteger(MediaFormat.KEY_CROP_RIGHT, -1);
        int bottom = format.getInteger(MediaFormat.KEY_CROP_BOTTOM, -1);
        if (width != buffer.getWidth() || height != buffer.getHeight() ||
                left != 0 || top != 0 || right != width - 1 || bottom != height - 1) {
            throw new IllegalStateException("PRIME2 requires a verified full-frame crop: " + format);
        }
        System.out.printf("crop frame=%d size=%dx%d rect=%d,%d,%d,%d%n",
                inspected + 1, width, height, left, top, right, bottom);
    }

    private void decode(MediaCodec codec, MediaFormat format, Handler handler) throws Exception {
        codec.setCallback(this, handler);
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_USE_BLOCK_MODEL);
        codec.start();
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(15);
        while (!outputEos) {
            Runnable event = events.poll(deadline - System.nanoTime(), TimeUnit.NANOSECONDS);
            if (event == null) {
                throw new IllegalStateException("timed out before output EOS");
            }
            event.run();
        }
        if (!inputEos || submitted != expectedFrames || inspected != submitted || !pendingPts.isEmpty()) {
            throw new IllegalStateException("missing output frames: " + inspected + "/" + expectedFrames);
        }
        if (retainYv12) {
            System.out.println("retained_checkpoint=after_output_eos");
            if (!checkRetainedBuffers(false)) {
                throw new IllegalStateException("retained YV12 changed before codec stop");
            }
        }
        codec.stop();
    }

    private static void printVendorParameters(String component) throws Exception {
        MediaCodec codec = MediaCodec.createByCodecName(component);
        try {
            ArrayList<String> names = new ArrayList<>(codec.getSupportedVendorParameters());
            Collections.sort(names);
            System.out.printf("component=%s vendor_parameters=%d%n", codec.getCanonicalName(), names.size());
            for (String name : names) {
                MediaCodec.ParameterDescriptor descriptor = codec.getParameterDescriptor(name);
                System.out.printf("%s type=%s%n", name, descriptor == null ? "unknown" : descriptor.getType());
            }
        } finally {
            codec.release();
        }
    }

    private static void runProbe(String[] args) throws Exception {
        System.load(args[0]);
        int colorFormat = Integer.decode(args[4]);
        int expectedFrames = Integer.parseInt(args[5]);
        if (colorFormat < 0 || expectedFrames < 1 || expectedFrames > 30) {
            throw new IllegalArgumentException("invalid color format or expected frame count");
        }
        MediaExtractor extractor = new MediaExtractor();
        try {
            try (FileInputStream fixture = new FileInputStream(args[2])) {
                extractor.setDataSource(fixture.getFD());
            }
            MediaFormat format = null;
            for (int i = 0; i < extractor.getTrackCount(); i++) {
                MediaFormat track = extractor.getTrackFormat(i);
                if (MediaFormat.MIMETYPE_VIDEO_AVC.equals(track.getString(MediaFormat.KEY_MIME))) {
                    extractor.selectTrack(i);
                    format = track;
                    break;
                }
            }
            if (format == null) {
                throw new IllegalArgumentException("fixture must have an AVC track");
            }
            if (colorFormat != 0) {
                format.setInteger(MediaFormat.KEY_COLOR_FORMAT, colorFormat);
            }
            // MediaCodec initializes its default event handler at construction.
            // app_process does not always prepare a Looper before calling main.
            if (Looper.myLooper() == null && Looper.getMainLooper() == null) {
                Looper.prepare();
            }
            String reference = args.length == 7 ? args[6] : null;
            boolean retainYv12 = "1".equals(System.getenv("MMGA_BLOCK_RETAIN_YV12"));
            if (!startMapperWorker(args[1], expectedFrames, reference)) {
                throw new IllegalStateException("failed to initialize native mapper worker");
            }
            boolean complete = false;
            try {
                MediaCodec codec = MediaCodec.createByCodecName(args[3]);
                HandlerThread callbacks = new HandlerThread("mmga-codec-probe");
                try {
                    callbacks.start();
                    String name = codec.getCanonicalName();
                    if ("1".equals(System.getenv("MMGA_BLOCK_STORAGE_TRACE"))) {
                        System.out.printf("probe_pid=%d%n", android.os.Process.myPid());
                    }
                    System.out.printf("component=%s hardware=%b requested_color=0x%x input_format=%s%n",
                            name, codec.getCodecInfo().isHardwareAccelerated(), colorFormat, format);
                    new BlockModelProbe(extractor, name, expectedFrames, retainYv12)
                            .decode(codec, format, new Handler(callbacks.getLooper()));
                } finally {
                    try {
                        codec.release();
                    } finally {
                        callbacks.quitSafely();
                        callbacks.join(2000);
                    }
                }
                if (retainYv12) {
                    System.out.println("retained_checkpoint=after_codec_release");
                    if (!checkRetainedBuffers(true)) {
                        throw new IllegalStateException("retained YV12 changed after codec release");
                    }
                }
                complete = true;
            } finally {
                if (!stopMapperWorker(complete) && complete) {
                    throw new IllegalStateException("mapper worker did not exit successfully");
                }
            }
        } finally {
            extractor.release();
        }
        System.out.printf("BLOCK_MODEL_RESULT=PASS submitted=%d inspected=%d eos=1%n",
                expectedFrames, expectedFrames);
    }

    public static void main(String[] args) {
        try {
            if (args.length == 2 && "vendor".equals(args[0])) {
                printVendorParameters(args[1]);
            } else if (args.length == 6 || args.length == 7) {
                runProbe(args);
            } else {
                System.err.println("usage: BlockModelProbe ABSOLUTE_JNI.so MAPPER_WORKER FIXTURE.mp4 COMPONENT COLOR EXPECTED_FRAMES [REFERENCE.yuv]");
                System.err.println("       BlockModelProbe vendor COMPONENT");
                System.exit(64);
            }
        } catch (Throwable failure) {
            System.err.println("BLOCK_MODEL_RESULT=FAIL");
            failure.printStackTrace();
            System.exit(1);
        }
    }
}
