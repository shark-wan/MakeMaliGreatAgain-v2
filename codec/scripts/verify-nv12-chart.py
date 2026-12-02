#!/usr/bin/env python3
"""Check tightly packed NV12 from the MMGA 720p chroma chart on stdin."""

import sys


WIDTH = 1280
HEIGHT = 720
FRAMES = 30
Y_BYTES = WIDTH * HEIGHT
FRAME_BYTES = Y_BYTES + Y_BYTES // 2
SAMPLE_X = (WIDTH // 4, 3 * WIDTH // 4)
SAMPLE_Y = (HEIGHT // 4, 3 * HEIGHT // 4)
TOLERANCE = 6


def main():
    for frame in range(FRAMES):
        pixels = sys.stdin.buffer.read(FRAME_BYTES)
        if len(pixels) != FRAME_BYTES:
            sys.exit(f"frame {frame}: expected {FRAME_BYTES} bytes, got {len(pixels)}")
        for row, y in enumerate(SAMPLE_Y):
            for column, x in enumerate(SAMPLE_X):
                quadrant = row * 2 + column
                level = (quadrant + frame) % 4
                uv_offset = Y_BYTES + (y // 2) * WIDTH + (x // 2) * 2
                actual = (pixels[y * WIDTH + x], pixels[uv_offset], pixels[uv_offset + 1])
                expected = (48 + 48 * level, 64 + 96 * (level % 2), 192 - 96 * (level // 2))
                if any(abs(a - b) > TOLERANCE for a, b in zip(actual, expected)):
                    sys.exit(f"frame {frame}, quadrant {quadrant}: YUV {actual} != {expected}")
    if sys.stdin.buffer.read(1):
        sys.exit(f"unexpected frame data after {FRAMES} frames")
    print(f"NV12_CHART_RESULT=PASS frames={FRAMES} samples={FRAMES * 4}")


if __name__ == "__main__":
    main()
