#!/bin/bash
# Build the LD_PRELOAD client trace for the ARM64 Debian test rootfs.
set -euo pipefail

if [[ $# -ne 1 ]]; then
    echo "usage: $0 OUTPUT_DIRECTORY" >&2
    exit 2
fi

output_dir=$1
mkdir -p "$output_dir"
cc -O2 -Wall -Wextra -Werror -shared -fPIC \
    -o "$output_dir/libmmga-wayland-egl-trace.so" \
    "$(dirname "$0")/wayland-egl-trace.c" \
    -ldl
file "$output_dir/libmmga-wayland-egl-trace.so"
