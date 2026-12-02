#!/usr/bin/env bash
set -euo pipefail

usage() {
    printf 'Usage: %s [--host-pid] ICD.so [LD_LIBRARY_PATH]\n' "$0" >&2
    printf '       %s [--host-pid] --mesa-stage STAGE [LD_LIBRARY_PATH]\n' "$0" >&2
    exit 2
}

project=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
host_pid=false
if [[ ${1:-} == --host-pid ]]; then
    host_pid=true
    shift
fi
mode=""
if [[ ${1:-} == --mesa-stage ]]; then
    mode=$1
    shift
fi
(( $# == 1 || $# == 2 )) || usage
target=$(realpath -e -- "$1")
icd=$target
library_path=${2:-}
if [[ -n $mode ]]; then
    mesa_lib="$target/usr/lib/aarch64-linux-gnu"
    icd="$mesa_lib/libvulkan_panfrost.so"
    glvnd="$target/usr/share/glvnd/egl_vendor.d/50_mesa.json"
    [[ -r $glvnd && -r $mesa_lib/dri/zink_dri.so ]] || usage
fi
[[ -f $icd ]] || usage

if "$host_pid"; then
    # Use the live Debian root from Android's initial PID namespace.
    # Match both namespaces so the comparison uses this container's files.
    {
        printf 'wanted_pid=%q\nwanted_mount=%q\n' "$(readlink /proc/1/ns/pid)" "$(readlink /proc/1/ns/mnt)"
        printf 'script=%q\nicd=%q\n' "$project/scripts/panvk-smoke.sh" "$icd"
        printf 'mode=%q\ntarget=%q\nlibrary_path=%q\n' "$mode" "$target" "$library_path"
        cat <<'ANDROID'
set -eu
for pid in $(pidof systemd); do
    test "$(readlink "/proc/$pid/ns/pid")" = "$wanted_pid" || continue
    test "$(readlink "/proc/$pid/ns/mnt")" = "$wanted_mount" || continue
    root="/proc/$pid/root"
    test -r "$root$script" && test -r "$root$icd" || continue
    printf 'Android PID namespace %s, Debian root %s\n' "$(readlink /proc/self/ns/pid)" "$root"
    set -- "$target" "$library_path"
    if test -n "$mode"; then set -- "$mode" "$@"; fi
    exec /system/bin/chroot "$root" /usr/bin/env -i PATH=/usr/bin:/bin HOME=/root \
        /bin/bash "$script" "$@"
done
printf 'Could not locate the active Debian container root from Android.\n' >&2
exit 1
ANDROID
    } | timeout -k 5s 310s adb -s "${ANDROID_SERIAL:-127.0.0.1:5555}" shell -T 'sh -s'
    exit
fi

if [[ -n $mode ]]; then
    library_path="$mesa_lib${library_path:+:$library_path}"
fi

ref="$project/CanKaoProjects/zenithblue-oss/panvk-kbase-android"
ref_pin=cf70e02b918e1864cbcd746a7fefa57b96c673ce
if ! git -C "$ref" cat-file -e "$ref_pin^{commit}" 2>/dev/null; then
    printf 'Missing PanVK reference commit %s in %s\n' "$ref_pin" "$ref" >&2
    exit 1
fi
mkdir -p "$project/build/panvk"
out=$(mktemp -d "$project/build/panvk/smoke.XXXXXXXX")
printf 'Logs and test binaries: %s\n' "$out"
mkdir -m 700 "$out/runtime" "$out/sources"
test_sources=(tests/vulkan-smoke tests/compute tests/offscreen tests/sync)
if [[ -n $mode ]]; then
    test_sources+=(tests/logic-op)
fi
git -C "$ref" archive "$ref_pin" -- "${test_sources[@]}" | tar -xf - -C "$out/sources"

python3 - "$out/icd.json" "$icd" <<'PY'
import json
from pathlib import Path
import sys

manifest = {"file_format_version": "1.0.0", "ICD": {"library_path": sys.argv[2], "api_version": "1.4.0"}}
Path(sys.argv[1]).write_text(json.dumps(manifest) + "\n")
PY

run_test() {
    local name=$1
    shift
    if ! env -u DISPLAY -u WAYLAND_DISPLAY -u WAYLAND_SOCKET -u LD_PRELOAD \
        -u VK_ICD_FILENAMES -u VK_ADD_DRIVER_FILES -u VK_INSTANCE_LAYERS \
        LC_ALL=C LD_LIBRARY_PATH="$library_path" XDG_RUNTIME_DIR="$out/runtime" \
        VK_DRIVER_FILES="$out/icd.json" VK_LOADER_LAYERS_DISABLE='~implicit~' \
        timeout -k 5s 35s "$@" >"$out/$name.log" 2>&1; then
        cat "$out/$name.log" >&2
        return 1
    fi
}

run_test vulkaninfo vulkaninfo --summary
if [[ $(grep -cE '^GPU[0-9]+:' "$out/vulkaninfo.log") != 1 ]] ||
    ! grep -Eq '^\s*deviceID\s*=\s*0xb8a31030\s*$' "$out/vulkaninfo.log" ||
    ! grep -Eq '^\s*driverID\s*=\s*DRIVER_ID_MESA_PANVK\s*$' "$out/vulkaninfo.log" ||
    ! grep -Eq '^\s*vendorID\s*=\s*0x13b5\s*$' "$out/vulkaninfo.log"; then
    printf 'Expected exactly one PanVK Mali-G615 GPU. See %s/vulkaninfo.log\n' "$out" >&2
    exit 1
fi
grep -E '^\s*(deviceName|deviceID|apiVersion|driverInfo)\s*=' "$out/vulkaninfo.log"

for source in vulkan-smoke/enumerate compute/compute offscreen/triangle sync/sync_test; do
    name=${source##*/}
    cc -O2 "$out/sources/tests/$source.c" -o "$out/$name" -ldl -lm
    run_test "$name" "$out/$name" "$icd"
    grep -E '^(C|D\+E|F|SYNC)-PASS$' "$out/$name.log"
done

if [[ -n $mode ]]; then
    logic_source="$out/sources/tests/logic-op"
    for shader in vert frag; do
        glslangValidator -V -x -o "$out/lop.$shader.hex" "$logic_source/lop.$shader" \
            >> "$out/logic-shaders.log" 2>&1 || { cat "$out/logic-shaders.log" >&2; exit 1; }
        { printf '{\n'; cat "$out/lop.$shader.hex"; printf '}\n'; } > "$out/lop.$shader.inc"
    done
    cc -O2 -I"$out" "$logic_source/lop.c" -o "$out/logic-op" -ldl
    run_test logic-op "$out/logic-op" "$icd"
    grep -Fx 'LOP-PASS 4/4' "$out/logic-op.log"

    cc -std=c11 -D_GNU_SOURCE -O2 -Wall -Wextra -Werror \
        $(pkg-config --cflags egl glesv2 libdrm) "$project/tests/zink-dmabuf.c" \
        -o "$out/zink-dmabuf" $(pkg-config --libs egl glesv2)
    for heap in system mtk_mm; do
        run_test "zink-$heap" env -u LIBGL_ALWAYS_SOFTWARE \
            LIBGL_DRIVERS_PATH="$mesa_lib/dri" MESA_LOADER_DRIVER_OVERRIDE=zink \
            GALLIUM_DRIVER=zink EGL_PLATFORM=surfaceless \
            __EGL_VENDOR_LIBRARY_FILENAMES="$glvnd" \
            "$out/zink-dmabuf" "/dev/dma_heap/$heap"
        printf 'DMA heap %s\n' "$heap"
        grep -E '^(Renderer:|EGL-.*PASS)' "$out/zink-$heap.log"
    done
fi
