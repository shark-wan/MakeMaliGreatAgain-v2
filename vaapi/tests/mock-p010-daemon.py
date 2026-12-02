#!/usr/bin/env python3
"""Serve controlled TVA v3 responses to local HEVC Main 10 and AV1 Main tests."""
import argparse
import array
import mmap
import os
import socket
import struct
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import nullcontext
from pathlib import Path


WIDTH = HEIGHT = 128
FRAMES = 30
PITCH = WIDTH * 2
UV_OFFSET = PITCH * HEIGHT
CONTROL_BYTES = 4096
SLOTS = 8
HELLO = 0x444D4400
CODEC_AV1 = 4
CODEC_HEVC_MAIN10 = 11
ENCODER_QUERY = 0xFFFFFFFF
DECODER_QUERY = 0xFFFFFFFE
LEGACY_FORMAT = 0xFFFFFFFF
SHM_FRAME = 0xFFFFFFFE
P010_FORMAT = 0xFFFFFFFD
P010_FOURCC = 0x30313050
SHM_MODES = {"shm", "unready-slot"}


def pack(*words):
    return struct.pack(f"!{len(words)}I", *words)


def recv_exact(conn, count):
    data = bytearray()
    while len(data) < count:
        chunk = conn.recv(count - len(data))
        if not chunk:
            assert not data, "truncated request"
            return None
        data.extend(chunk)
    return data


def send_handshake(conn, path, shm, frame_bytes):
    st = path.stat()
    conn.sendall(pack(0, 2 if shm else 0, 0x80000000,
                      st.st_dev >> 32, st.st_dev & 0xFFFFFFFF,
                      st.st_ino >> 32, st.st_ino & 0xFFFFFFFF))
    if not shm:
        return None
    total = CONTROL_BYTES + SLOTS * frame_bytes
    fd = os.memfd_create("mmga-p010-test")
    try:
        os.ftruncate(fd, total)
        pool = mmap.mmap(fd, total)
        msg = pack(SLOTS, frame_bytes, total)
        assert conn.sendmsg([msg], [(socket.SOL_SOCKET, socket.SCM_RIGHTS,
                                     array.array("i", [fd]))]) == len(msg)
        return pool
    finally:
        os.close(fd)


def send_frame(conn, pool, dimensions, unit, row, ready=True):
    width, height = dimensions
    frame_bytes = len(row)
    if pool is None:
        conn.sendall(pack(width, height, frame_bytes, unit) + row)
        return
    first = (unit - 1) % SLOTS
    deadline = time.monotonic() + 5
    while True:
        for offset in range(SLOTS):
            slot = (first + offset) % SLOTS
            if struct.unpack_from("=I", pool, 4 * slot)[0] == 0:
                break
        else:
            assert time.monotonic() < deadline, "client did not release an SHM slot"
            time.sleep(0.001)
            continue
        break
    position = CONTROL_BYTES + slot * frame_bytes
    pool[position:position + frame_bytes] = row
    if ready:
        struct.pack_into("=I", pool, 4 * slot, 1)
    conn.sendall(pack(width, height, SHM_FRAME, slot, frame_bytes, unit))


def av1_unit_has_picture(payload):
    offset = 0
    pictures = 0
    while offset < len(payload):
        header = payload[offset]
        assert header & 2, "expected size on low-overhead AV1 OBU"
        pictures += ((header >> 3) & 15) in {3, 6}
        offset += 1 + bool(header & 4)
        size = 0
        for shift in range(0, 56, 7):
            assert offset < len(payload), "truncated AV1 OBU size"
            byte = payload[offset]
            size |= (byte & 127) << shift
            offset += 1
            if not byte & 128:
                break
        else:
            raise AssertionError("invalid AV1 OBU size")
        offset += size
        assert offset <= len(payload), "truncated AV1 OBU payload"
    assert pictures <= 1, "AV1 fixture must have one visible picture per temporal unit"
    return pictures == 1


def hevc_unit_has_picture(payload):
    assert payload.startswith((b"\x00\x00\x01", b"\x00\x00\x00\x01"))
    offset = 3 if payload[2] == 1 else 4
    return ((payload[offset] >> 1) & 0x3F) <= 31


def decode(conn, path, args, reference, codec):
    frame_bytes = len(reference) // args.frames
    unit_has_picture = av1_unit_has_picture if codec == CODEC_AV1 else hevc_unit_has_picture
    capture_context = args.av1_capture.open("xb") if args.av1_capture else nullcontext()
    with conn, capture_context as capture:
        pool = send_handshake(conn, path, args.mode in SHM_MODES, frame_bytes)
        try:
            decode_frames(conn, pool, args, reference, frame_bytes,
                          codec, unit_has_picture, capture)
        finally:
            if pool is not None:
                pool.close()


def decode_frames(conn, pool, args, reference, frame_bytes, codec,
                  unit_has_picture, capture):
    mode, frame_count, drain_tail = args.mode, args.frames, args.drain_tail
    width, height = args.width, args.height
    dimensions = (width, height)
    if mode == "legacy-format":
        conn.sendall(pack(0, 1, LEGACY_FORMAT))
        return
    if codec == CODEC_AV1:
        conn.sendall(pack(0, 1, LEGACY_FORMAT, width, height, width, height,
                          0, 0, width - 1, height - 1))
    else:
        conn.sendall(pack(0, 1, P010_FORMAT, P010_FOURCC, WIDTH, HEIGHT,
                          PITCH, PITCH, 0, UV_OFFSET - (4 if mode == "bad-layout" else 0)))
    if mode == "bad-layout":
        return
    if mode == "short-frame":
        conn.sendall(pack(width, height, frame_bytes, 1) + reference[:64])
        return
    if mode == "unready-slot":
        send_frame(conn, pool, dimensions, 1, reference[:frame_bytes], ready=False)
        return

    units = drains = 0
    last_picture_ns = None
    while header := recv_exact(conn, 4):
        size, = struct.unpack("!I", header)
        if not size:
            if drain_tail:
                assert units == frame_count, f"premature drain after {units} pictures"
                assert drains == 0, "duplicate wire drain"
                drains += 1
                delay_ms = (time.monotonic_ns() - last_picture_ns) / 1_000_000
                print(f"drain_after={units} delay_ms={delay_ms:.3f}", flush=True)
                for frame in range(frame_count - drain_tail + 1, frame_count + 1):
                    send_frame(conn, pool, dimensions, frame,
                               reference[(frame - 1) * frame_bytes:frame * frame_bytes])
            continue
        payload = recv_exact(conn, size)
        assert payload, "truncated decode unit"
        if capture is not None:
            capture.write(payload)
        if not unit_has_picture(payload):
            continue
        units += 1
        assert units <= frame_count, f"extra decoded picture {units}"
        if units <= frame_count - drain_tail:
            send_frame(conn, pool, dimensions, units,
                       reference[(units - 1) * frame_bytes:units * frame_bytes])
        if units == frame_count:
            last_picture_ns = time.monotonic_ns()
            if not drain_tail:
                break
    assert units == frame_count, f"received {units} pictures"
    if drain_tail:
        assert drains == 1, "did not receive an EOF drain"
        print(f"frames={units} drains={drains}", flush=True)
        return
    print(f"frames={units}")
    while conn.recv(4096):
        pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path)
    parser.add_argument("reference", type=Path)
    parser.add_argument("mode")
    parser.add_argument("--drain-tail", type=int, choices=[1, 2], default=0)
    parser.add_argument("--sessions", type=int, choices=[0, 1, 2])
    parser.add_argument("--codec", choices=["hevc-main10", "av1"], default="hevc-main10")
    parser.add_argument("--width", type=int, default=WIDTH)
    parser.add_argument("--height", type=int, default=HEIGHT)
    parser.add_argument("--frames", type=int, default=FRAMES)
    parser.add_argument("--av1-capture", type=Path, help="write AV1 decode units to a new OBU file")
    args = parser.parse_args()
    path, mode = args.path, args.mode
    codec = CODEC_AV1 if args.codec == "av1" else CODEC_HEVC_MAIN10
    if codec != CODEC_AV1 and (args.width, args.height, args.frames) != (WIDTH, HEIGHT, FRAMES):
        parser.error("custom geometry and frame count are only supported for AV1")
    if (args.width <= 0 or args.width % 2 or args.height <= 0 or args.height % 2
            or args.frames <= args.drain_tail):
        parser.error("geometry must be positive and even, and frame count must exceed the drain tail")
    frame_bytes = args.width * args.height * 3
    if codec == CODEC_AV1:
        frame_bytes //= 2
    reference = args.reference.read_bytes()
    assert len(reference) == args.frames * frame_bytes
    queries = {"disabled": {ENCODER_QUERY}, "legacy": {ENCODER_QUERY, DECODER_QUERY},
               "enabled": {ENCODER_QUERY, DECODER_QUERY}}
    expected_queries = queries.get(mode, {ENCODER_QUERY, DECODER_QUERY}
                                   if mode in {"inline", "shm"} else set()).copy()
    sessions = args.sessions if args.sessions is not None else (0 if mode in queries else 1)
    if (args.drain_tail or args.sessions is not None or codec == CODEC_AV1) and (
            mode not in {"inline", "shm"}):
        parser.error("drain, session overrides and AV1 require inline or shm")
    if args.av1_capture and (codec != CODEC_AV1 or sessions != 1):
        parser.error("AV1 capture requires one AV1 session")

    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener, \
         ThreadPoolExecutor(max_workers=max(sessions, 1)) as decoders:
        listener.bind(os.fspath(path))
        listener.listen()
        listener.settimeout(10)
        active = []
        while expected_queries or len(active) < sessions:
            conn, _ = listener.accept()
            conn.settimeout(10)
            hello = struct.unpack("!6I", recv_exact(conn, 24))
            print(f"hello={hello}", flush=True)
            if hello[2] in expected_queries:
                with conn:
                    query = hello[2]
                    expected_queries.remove(query)
                    assert hello == (HELLO, 3, query, 0, 0, 0)
                    if query == ENCODER_QUERY:
                        conn.sendall(pack(0x54564145, 0, 0))
                    elif mode == "legacy":
                        conn.sendall(pack(2, 0, 0))
                    else:
                        conn.sendall(pack(0x54564144, 1, 0))
            else:
                assert not expected_queries and len(active) < sessions
                assert hello == (HELLO, 3, codec, args.width, args.height,
                                 2 if mode in SHM_MODES else 0)
                active.append(decoders.submit(decode, conn, path, args, reference, codec))
        for session in active:
            session.result()


if __name__ == "__main__":
    main()
