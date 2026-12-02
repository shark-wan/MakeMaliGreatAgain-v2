#!/usr/bin/env bash
#
# mmga-hostpid-smoke.sh - Run the PanVK/Zink smoke tests inside a Droidspaces
# container's real mount context while keeping the GPU-using process in the
# Android initial PID namespace. This is the startup path that lets ordinary
# desktop UIDs create a Mali kbase context, which the container's nested PID
# namespace cannot do (KBASE_IOCTL_SET_FLAGS -> ENOMEM).
#
# It builds scripts/mmga-hostpid-exec.c, stages the Mesa build and Wayland
# prefix into a throwaway container-visible directory, and drives the tests as
# the requested UID. It never enters the container PID namespace, never mounts
# anything into the running container's mount tree, and never edits the Debian
# container's config or permissions.
#
# Usage:
#   scripts/mmga-hostpid-smoke.sh [options] STAGE_DIR
#
#   STAGE_DIR   Mesa install prefix that contains usr/lib/aarch64-linux-gnu
#               (e.g. the `stage/` printed by scripts/build-panvk.sh)
#
# Options:
#   --container NAME   Droidspaces container name (default: Debian)
#   --target-pid PID   use this PID instead of resolving via `droidspaces pid`
#   --uid U            UID to run tests as (default: 1000)
#   --gid G            GID to run tests as (default: 1000)
#   --groups G1,G2     supplementary groups (default: 786 = droidspaces-gpu)
#   --adb SERIAL       adb serial (default: 127.0.0.1:5555)
#   --wayland-lib DIR  Wayland libs providing wl_fixes_interface (required if
#                      the build did not install them into STAGE_DIR)
#   --reference DIR    panvk-kbase-android clone (default: local CanKaoProjects)
#   --keep             keep the staged bundle and print its path
#
# Exit status is non-zero if any stage fails.
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
adb_serial=${ANDROID_SERIAL:-127.0.0.1:5555}
container=Debian
target_pid=""
uid=1000
gid=1000
groups=786
wayland_lib=""
reference=/root/MakeMaliGreatAgain/CanKaoProjects/zenithblue-oss/panvk-kbase-android
ref_pin=cf70e02b918e1864cbcd746a7fefa57b96c673ce
keep=0

die() { printf 'mmga-hostpid-smoke: %s\n' "$*" >&2; exit 1; }

while (( $# )); do
    case $1 in
        --container) container=$2; shift 2 ;;
        --target-pid) target_pid=$2; shift 2 ;;
        --uid) uid=$2; shift 2 ;;
        --gid) gid=$2; shift 2 ;;
        --groups) groups=$2; shift 2 ;;
        --adb) adb_serial=$2; shift 2 ;;
        --wayland-lib) wayland_lib=$2; shift 2 ;;
        --reference) reference=$2; shift 2 ;;
        --keep) keep=1; shift ;;
        -h|--help) sed -n '2,40p' "$0"; exit 0 ;;
        -*) die "unknown option: $1" ;;
        *) break ;;
    esac
done
(( $# == 1 )) || die "need exactly one STAGE_DIR"
stage=$(cd -- "$1" && pwd -P)
mesa_lib="$stage/usr/lib/aarch64-linux-gnu"
[[ -r $mesa_lib/libvulkan_panfrost.so ]] || die "no libvulkan_panfrost.so under $mesa_lib"

# 1. Build the static launcher (it must run from the Android init namespace,
#    which does not share the container's dynamic loader).
mkdir -p "$project/build/runtime"
launcher="$project/build/runtime/mmga-hostpid-exec"
cc -O2 -Wall -Wextra -static -o "$launcher" "$project/scripts/mmga-hostpid-exec.c"
launcher_sha=$(sha256sum "$launcher" | cut -d' ' -f1)
icd_sha=$(sha256sum "$mesa_lib/libvulkan_panfrost.so" | cut -d' ' -f1)

# 2. Resolve the target init PID if not supplied.
if [[ -z $target_pid ]]; then
    target_pid=$("adb" -s "$adb_serial" shell "/data/local/Droidspaces/bin/droidspaces pid $container" 2>/dev/null | tr -d '\r')
fi
[[ $target_pid =~ ^[0-9]+$ ]] || die "could not resolve container PID for '$container'"

# 3. Stage a throwaway, world-readable test bundle inside the container mount
#    tree (this shell already runs in that tree). Path is unique to this track.
bundle="/tmp/mmga-runtime-smoke"
mkdir -p "$bundle/stage" "$bundle/run"
cp -a "$stage/usr" "$bundle/stage/"
if [[ -n $wayland_lib ]]; then
    cp -a "$wayland_lib" "$bundle/wayland-lib"
fi
extra_lib=""
[[ -d $bundle/wayland-lib ]] && extra_lib=":$bundle/wayland-lib"
cat > "$bundle/icd.json" <<EOF
{"file_format_version":"1.0.0","ICD":{"library_path":"$bundle/stage/usr/lib/aarch64-linux-gnu/libvulkan_panfrost.so","api_version":"1.4.0"}}
EOF
chmod -R a+rX "$bundle/stage"; chown -R "$uid:$gid" "$bundle/run"
chmod 755 "$bundle"; chmod 644 "$bundle/icd.json"

# 4. Build the test binaries against the pinned reference sources.
mkdir -p "$bundle/src"
git -C "$reference" cat-file -e "$ref_pin^{commit}" || die "missing reference commit $ref_pin"
git -C "$reference" archive "$ref_pin" -- \
    tests/vulkan-smoke tests/compute tests/offscreen tests/sync tests/logic-op \
    | tar -xf - -C "$bundle/src"
cc -O2 "$bundle/src/tests/vulkan-smoke/enumerate.c" -o "$bundle/enumerate" -ldl
cc -O2 "$bundle/src/tests/compute/compute.c" -o "$bundle/compute" -ldl -lm
cc -O2 "$bundle/src/tests/offscreen/triangle.c" -o "$bundle/triangle" -ldl -lm
cc -O2 "$bundle/src/tests/sync/sync_test.c" -o "$bundle/sync_test" -ldl
if command -v glslangValidator >/dev/null && [[ -d $bundle/src/tests/logic-op ]]; then
    for s in vert frag; do
        glslangValidator -V -x -o "$bundle/lop.$s.hex" "$bundle/src/tests/logic-op/lop.$s" >/dev/null
        { printf '{\n'; cat "$bundle/lop.$s.hex"; printf '}\n'; } > "$bundle/lop.$s.inc"
    done
    cc -O2 -I"$bundle" "$bundle/src/tests/logic-op/lop.c" -o "$bundle/logic-op" -ldl
fi
if pkg-config --exists egl glesv2 2>/dev/null; then
    cc -std=c11 -D_GNU_SOURCE -O2 -Wall -Wextra -Werror \
        $(pkg-config --cflags egl glesv2 libdrm) "$project/tests/zink-dmabuf.c" \
        -o "$bundle/zink-dmabuf" $(pkg-config --libs egl glesv2)
fi
chmod -R a+rX "$bundle"

# 5. Push the launcher and run everything from the Android initial PID
#    namespace. --mount-proc gives a fresh procfs bound to that namespace so
#    /proc/self resolves; hidepid=2 is applied when supported.
remote="/data/local/tmp/mmga-runtime-smoke"
"adb" -s "$adb_serial" push "$launcher" "$remote" >/dev/null
"adb" -s "$adb_serial" shell "chmod 755 $remote" >/dev/null

echo "launcher_sha=$launcher_sha"
echo "icd_sha=$icd_sha"
echo "target_pid=$target_pid uid=$uid gid=$gid groups=$groups"
echo "bundle=$bundle"

bundle_lib="$bundle/stage/usr/lib/aarch64-linux-gnu"
base_env="env -i PATH=/usr/bin:/bin HOME=/tmp XDG_RUNTIME_DIR=$bundle/run VK_LOADER_LAYERS_DISABLE=~implicit~ LD_LIBRARY_PATH=$bundle_lib$extra_lib"

run_as() { # <label> <env-string> <command...>
    local label=$1 envstr=$2; shift 2
    echo "===== $label ====="
    "adb" -s "$adb_serial" shell \
        "$remote --target-pid $target_pid --uid $uid --gid $gid --groups $groups --chdir $bundle/run -- /usr/bin/$envstr $* 2>&1" \
        | grep -vE 'Layer "VK_LAYER|^MESA: info:' || true
}

run_as vulkaninfo "$base_env VK_DRIVER_FILES=$bundle/icd.json /usr/bin/vulkaninfo --summary" \
    | sed -n '1,200p'
"adb" -s "$adb_serial" shell \
    "$remote --target-pid $target_pid --uid $uid --gid $gid --groups $groups --chdir $bundle/run -- /usr/bin/$base_env VK_DRIVER_FILES=$bundle/icd.json /usr/bin/vulkaninfo --summary 2>&1" \
    | grep -q 'DRIVER_ID_MESA_PANVK' || die "PanVK not enumerated"

icd="$bundle/stage/usr/lib/aarch64-linux-gnu/libvulkan_panfrost.so"
for t in enumerate compute triangle sync_test; do
    run_as "$t" "$base_env $bundle/$t $icd"
done
if [[ -x $bundle/logic-op ]]; then
    run_as logic-op "$base_env $bundle/logic-op $icd"
fi
if [[ -x $bundle/zink-dmabuf ]]; then
    glvnd="$bundle/stage/usr/share/glvnd/egl_vendor.d/50_mesa.json"
    for heap in system mtk_mm; do
        echo "===== zink-$heap ====="
        "adb" -s "$adb_serial" shell \
            "$remote --target-pid $target_pid --uid $uid --gid $gid --groups $groups --chdir $bundle/run -- /usr/bin/env -i PATH=/usr/bin:/bin HOME=/tmp XDG_RUNTIME_DIR=$bundle/run LIBGL_DRIVERS_PATH=$bundle_lib/dri MESA_LOADER_DRIVER_OVERRIDE=zink GALLIUM_DRIVER=zink EGL_PLATFORM=surfaceless __EGL_VENDOR_LIBRARY_FILENAMES=$glvnd LD_LIBRARY_PATH=$bundle_lib$extra_lib $bundle/zink-dmabuf /dev/dma_heap/$heap 2>&1" \
            | grep -E 'Renderer:|PASS|FAIL' || true
    done
fi

if (( ! keep )); then
    echo "bundle kept at $bundle (remove manually when done)"
fi
