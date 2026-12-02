#!/usr/bin/env python3
"""Check the Linux DMA-BUF operations used in the Firefox VA-API test."""

import fcntl
import mmap
import os
from pathlib import Path
import stat
import struct


HEAP = Path("/dev/dma_heap/system")
# _IOWR('H', 0, struct dma_heap_allocation_data) on arm64 and x86-64.
DMA_HEAP_IOCTL_ALLOC = 0xC0184800
ALLOCATION = struct.Struct("=QIIQ")


def main():
    print(f"uid={os.getuid()} gid={os.getgid()} groups={os.getgroups()}")
    try:
        label = Path("/proc/self/attr/current").read_text().rstrip("\0\n")
        print(f"security_context={label}")
    except OSError as error:
        print(f"security_context unavailable: {error}")

    # The AVC fixture allocates a 640x368 NV12 surface with a 4096-byte UV
    # offset alignment and rounds the complete allocation to the page size.
    uv_offset = (640 * 368 + 4095) // 4096 * 4096
    used_size = uv_offset + 640 * 184
    page_size = os.sysconf("SC_PAGE_SIZE")
    size = (used_size + page_size - 1) // page_size * page_size
    print(f"heap={HEAP} size={size} page_size={page_size}")

    fds = []
    stage = "stat(heap)"
    try:
        node = HEAP.stat()
        print(f"{stage}: mode={stat.filemode(node.st_mode)} uid={node.st_uid} "
              f"gid={node.st_gid} rdev={os.major(node.st_rdev)}:{os.minor(node.st_rdev)}")

        stage = "open(heap, O_RDONLY)"
        heap_fd = os.open(HEAP, os.O_RDONLY | os.O_CLOEXEC)
        fds.append(heap_fd)
        print(f"{stage}: ok")

        stage = "DMA_HEAP_IOCTL_ALLOC"
        request = bytearray(ALLOCATION.pack(size, 0, os.O_RDWR | os.O_CLOEXEC, 0))
        fcntl.ioctl(heap_fd, DMA_HEAP_IOCTL_ALLOC, request)
        _, dmabuf_fd, _, _ = ALLOCATION.unpack(request)
        fds.append(dmabuf_fd)
        print(f"{stage}: ok")

        stage = "fstat(dmabuf)"
        print(f"{stage}: size={os.fstat(dmabuf_fd).st_size}")

        stage = "F_DUPFD_CLOEXEC(dmabuf)"
        import_fd = fcntl.fcntl(dmabuf_fd, fcntl.F_DUPFD_CLOEXEC, 0)
        fds.append(import_fd)
        print(f"{stage}: ok")

        stage = "mmap(dmabuf, PROT_READ|PROT_WRITE, MAP_SHARED)"
        with mmap.mmap(import_fd, size, flags=mmap.MAP_SHARED,
                       prot=mmap.PROT_READ | mmap.PROT_WRITE):
            print(f"{stage}: ok")
    except OSError as error:
        print(f"{stage}: errno={error.errno} {error.strerror}")
        return 1
    finally:
        for fd in reversed(fds):
            os.close(fd)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
