import argparse
import ctypes
import fcntl
import mmap
import os
from pathlib import Path
import struct
import subprocess
import sys

parser = argparse.ArgumentParser(description="Import a synthetic NV12 DMA-BUF with Debian ARM64 Mesa")
parser.add_argument("rootfs", type=Path)
parser.add_argument("probe", type=Path)
parser.add_argument(
    "--firefox-shim", type=Path,
    help="exercise Firefox's no-config EGL context, library priority and Termux VA preload",
)
args = parser.parse_args()
root = args.rootfs.resolve()
probe = args.probe.resolve()
lib = root / "usr/lib/aarch64-linux-gnu"
luma = bytes([0x52]) * (640 * 368 - 1) + bytes([0x91])
chroma_offset = 237568
chroma = bytes([0x65, 0xbb]) * (320 * 184 - 1) + bytes([0x2d, 0x79])
padding = bytes([0xde]) * (chroma_offset - len(luma))
frame = luma + padding + chroma
page_size = os.sysconf("SC_PAGESIZE")
size = ((len(frame) + page_size - 1) // page_size) * page_size

memfd = os.memfd_create("mmga-nv12-control", os.MFD_ALLOW_SEALING)
if os.write(memfd, frame) != len(frame):
    raise OSError("short write to NV12 fixture")
os.ftruncate(memfd, size)
fcntl.fcntl(memfd, fcntl.F_ADD_SEALS, fcntl.F_SEAL_SHRINK)

device = os.open("/dev/udmabuf", os.O_RDWR)
# _IOW('u', 0x42, struct udmabuf_create), from linux/udmabuf.h.
request = ctypes.create_string_buffer(struct.pack("=IIQQ", memfd, 0, 0, size))
libc = ctypes.CDLL(None, use_errno=True)
libc.ioctl.argtypes = (ctypes.c_int, ctypes.c_ulong, ctypes.c_void_p)
dmabuf = libc.ioctl(device, 0x40187542, request)
if dmabuf < 0:
    error = ctypes.get_errno()
    raise OSError(error, os.strerror(error), "/dev/udmabuf")

os.close(device)
os.close(memfd)

with mmap.mmap(dmabuf, size, access=mmap.ACCESS_READ) as view:
    for offset in (0, len(luma), chroma_offset, len(frame) - 2):
        print(f"dmabuf offset={offset} bytes={view[offset:offset + 2].hex()}", flush=True)

env = os.environ | {
    "LIBGL_ALWAYS_SOFTWARE": "1",
    "LIBGL_KOPPER_DISABLE": "1",
    "MESA_LOADER_DRIVER_OVERRIDE": "swrast",
    "GALLIUM_DRIVER": "llvmpipe",
    "LIBGL_DRIVERS_PATH": str(lib / "dri"),
    "__EGL_VENDOR_LIBRARY_FILENAMES": str(root / "usr/share/glvnd/egl_vendor.d/50_mesa.json"),
    "QEMU_LD_PREFIX": str(root),
}
library_path = str(lib)
guest_environment = []
probe_args = []
if args.firefox_shim:
    mmga = root / "opt/mmga/mesa-26.3.0"
    wayland = root / "opt/mmga/wayland-1.26.0"
    library_path += f":{mmga}/lib/aarch64-linux-gnu:{wayland}/lib"
    env |= {
        "GBM_BACKEND": "dri",
        "GBM_BACKENDS_PATH": str(lib / "gbm"),
        "MESA_SHADER_CACHE_DISABLE": "1",
        "MMGA_EGL_WAYLAND_KOPPER": "1",
        "PANVK_KBASE_DRI3": "1",
    }
    guest_environment = ["-E", "LD_DEBUG=libs", "-E", f"LD_PRELOAD={args.firefox_shim.resolve(strict=True)}"]
    probe_args = ["firefox-context"]
command = ["qemu-aarch64", "-E", f"LD_LIBRARY_PATH={library_path}", *guest_environment, str(probe)]
statuses = []
for platform in ("surfaceless", "device"):
    result = subprocess.run(
        command + [platform, str(dmabuf), *probe_args], pass_fds=(dmabuf,), env=env, timeout=60
    )
    statuses.append(result.returncode)
    print(f"platform={platform} exit={result.returncode}", flush=True)
os.close(dmabuf)
sys.exit(any(statuses))
