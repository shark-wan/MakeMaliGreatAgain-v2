#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/scripts/ndk-avc.sh"
"$cc" --target=aarch64-linux-android29 --sysroot="$p/sysroot" \
    -resource-dir "$resource" -O2 -Wall -Wextra -Werror -std=c11 \
    -c "$root/probe/mtk_avc_probe.c" -o "$objects/probe.o"
link_avc_probe 29 "$root/build/mtk-avc-probe" "$objects/probe.o" -lmediandk
