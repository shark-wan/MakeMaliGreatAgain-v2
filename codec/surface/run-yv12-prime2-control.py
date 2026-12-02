#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
import argparse
import fcntl
import os
import pathlib
import struct
import subprocess


def run_control():
    parser = argparse.ArgumentParser(description="Run the ARM64 PRIME2 control on Kubuntu")
    parser.add_argument("probe", type=pathlib.Path)
    parser.add_argument("sysroot", type=pathlib.Path)
    parser.add_argument("va_libdir", type=pathlib.Path)
    parser.add_argument("drm_device")
    parser.add_argument("--planes", type=pathlib.Path)
    args = parser.parse_args()

    size = 28672
    # UDMABUF_CREATE from linux/udmabuf.h on the x86_64 build host.
    create = 0x40187542
    memfd = os.memfd_create("mmga-yv12-prime2", os.MFD_ALLOW_SEALING | os.MFD_CLOEXEC)
    udmabuf = dma = -1
    try:
        os.ftruncate(memfd, size)
        for offset, value, length in ((0, 27, 16384), (16384, 183, 4096), (20480, 91, 4096)):
            if os.pwrite(memfd, bytes([value]) * length, offset) != length:
                raise OSError("short write preparing the Y/V/U planes")
        if args.planes:
            for offset, pitch, rows, padding in ((0, 128, 128, 2), (16384, 64, 64, 1), (20480, 64, 64, 1)):
                for row in range(rows):
                    if os.pwrite(memfd, b"\xef" * padding, offset + (row + 1) * pitch - padding) != padding:
                        raise OSError("short write preparing the crop padding")
        fcntl.fcntl(memfd, fcntl.F_ADD_SEALS, fcntl.F_SEAL_SHRINK)
        udmabuf = os.open("/dev/udmabuf", os.O_RDWR | os.O_CLOEXEC)
        request = bytearray(struct.pack("=IIQQ", memfd, 1, 0, size))
        dma = fcntl.ioctl(udmabuf, create, request)
        arm_libdir = args.sysroot.resolve() / "usr/lib/aarch64-linux-gnu"
        va_libdir = args.va_libdir.resolve()
        env = {
            "PATH": os.environ["PATH"],
            "LIBVA_DRIVER_NAME": "termuxva",
            "LIBVA_DRIVERS_PATH": str(va_libdir / "dri"),
            "TERMUX_VA_BRIDGE": "1",
            "TERMUX_VA_GPU_BACKEND": "sw",
        }
        command = [
            "qemu-aarch64", "-L", str(args.sysroot.resolve()),
            "-E", f"LD_LIBRARY_PATH={arm_libdir}:{va_libdir}",
            str(args.probe.resolve()), str(dma), args.drm_device,
        ]
        if args.planes:
            command.append(str(args.planes.resolve()))
        child = subprocess.Popen(command, env=env, pass_fds=(dma,))
    finally:
        for fd in (dma, udmabuf, memfd):
            if fd >= 0:
                os.close(fd)
    return child.wait()


if __name__ == "__main__":
    raise SystemExit(run_control())
