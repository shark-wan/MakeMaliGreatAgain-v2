#!/usr/bin/env bash
#
# Run the glibc compute probe as an ordinary UID through runtime c9c3be7's
# host-PID entrypoint, with the correct Mesa stage and Wayland prefix.
# Refuses to start any GPU work without MMGA_GPU_SLOT_ACK=1.
set -euo pipefail
project=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
runtime=${MMGA_RUNTIME:-/root/mmga-sessions/runtime}
adb_serial=${ANDROID_SERIAL:-127.0.0.1:5555}
container=${MMGA_CONTAINER:-Debian}
uid=${MMGA_UID:-1000}
gid=${MMGA_GID:-1000}
groups=${MMGA_GROUPS:-786}
stage=${MMGA_PANVK_STAGE:-/root/MakeMaliGreatAgain/build/panvk/source.7Qqq6gXI/stage}
wayland=${MMGA_WAYLAND_PREFIX:-/root/MakeMaliGreatAgain/build/panvk/wayland-prefix/lib}
frames=${MMGA_FRAMES:-10}
warmup=${MMGA_WARMUP:-2}
timestamps=${MMGA_TIMESTAMPS:-broad}
barrier=${MMGA_COMPUTE_BARRIER:-none}
dispatches=${MMGA_COMPUTE_DISPATCHES:-1}
workload=${MMGA_COMPUTE_WORKLOAD:-recurrence}
memory_type=${MMGA_COMPUTE_MEMORY_TYPE:-}
local_size=${MMGA_RECURRENCE_LOCAL_SIZE:-4}
[[ ${MMGA_GPU_SLOT_ACK:-0} == 1 ]] || {
    printf 'run-panvk-compute: GPU run refused without MMGA_GPU_SLOT_ACK=1\n' >&2
    exit 1
}
case $timestamps in
    broad|compute|per-dispatch|off) ;;
    *) echo "run-panvk-compute: invalid MMGA_TIMESTAMPS" >&2; exit 1 ;;
esac
case $barrier in
    none|execution|memory) ;;
    *) echo "run-panvk-compute: invalid MMGA_COMPUTE_BARRIER" >&2; exit 1 ;;
esac
mesa=$stage/usr/lib/aarch64-linux-gnu
[[ -r $mesa/libvulkan_panfrost.so ]] || {
    printf 'missing PanVK stage: %s\n' "$stage" >&2; exit 1
}
[[ -d $wayland ]] || {
    printf 'missing Wayland prefix: %s\n' "$wayland" >&2; exit 1
}
case $workload in
    recurrence) build=$project/build/perf ;;
    vector-add|nonlinear) build=$project/build/perf/$workload ;;
    *) echo "run-panvk-compute: unknown compute workload" >&2; exit 1 ;;
esac
case $local_size in
    4) ;;
    16|32|64|128)
        if [[ $workload == vector-add ]]; then
            echo 'MMGA_RECURRENCE_LOCAL_SIZE only applies to the recurrence workload' >&2
            exit 1
        fi
        build+=/local-$local_size
        ;;
    *) echo "run-panvk-compute: invalid recurrence workgroup size" >&2; exit 1 ;;
esac
case ${MMGA_RECURRENCE_UNROLL:-1} in
    1) ;;
    8)
        if [[ $workload != recurrence || ${MMGA_COMPUTE_RECURRENCE:-affine} != affine ]]; then
            echo 'MMGA_RECURRENCE_UNROLL=8 requires the affine recurrence workload' >&2
            exit 2
        fi
        build+=/unroll-8
        ;;
    *) echo 'MMGA_RECURRENCE_UNROLL must be 1 or 8' >&2; exit 2 ;;
esac
[[ $dispatches =~ ^[1-9][0-9]?$ && ( -z $memory_type || $memory_type =~ ^[0-9]{1,2}$ ) ]] ||
    { echo "run-panvk-compute: invalid dispatch count or memory type" >&2; exit 1; }
options="--dispatches $dispatches --list-memory --barrier $barrier"
[[ -z $memory_type ]] || options+=" --memory-type $memory_type"
bin=$build/compute-timing-linux
[[ -x $bin ]] || {
    printf 'build first: scripts/run-compute-perf.sh build\n' >&2; exit 1
}
mkdir -p "$project/build/perf/logs"
bundle=/tmp/mmga-perf-panvk-$(date -u +%Y%m%dT%H%M%SZ)-$$
mkdir -p "$bundle/stage" "$bundle/run"
cp -a "$stage/usr" "$bundle/stage/"
cp -a "$wayland" "$bundle/wayland-lib"
cp "$bin" "$bundle/compute-timing"
cat > "$bundle/icd.json" <<JSON
{"file_format_version":"1.0.0","ICD":{"library_path":"$bundle/stage/usr/lib/aarch64-linux-gnu/libvulkan_panfrost.so","api_version":"1.4.0"}}
JSON
chmod -R a+rX "$bundle/stage" "$bundle/wayland-lib" "$bundle/compute-timing"
chmod 755 "$bundle"; chmod 644 "$bundle/icd.json"
chown -R "$uid:$gid" "$bundle/run"

launcher=$runtime/build/runtime/mmga-hostpid-exec
if [[ ! -x $launcher ]]; then
    mkdir -p "$(dirname -- "$launcher")"
    cc -O2 -Wall -Wextra -static -o "$launcher" \
        "$runtime/scripts/mmga-hostpid-exec.c"
fi
target_pid=$(adb -s "$adb_serial" shell \
    "/data/local/Droidspaces/bin/droidspaces pid $container" 2>/dev/null | tr -d '\r')
[[ $target_pid =~ ^[0-9]+$ ]] || {
    printf 'cannot resolve container PID for %s\n' "$container" >&2; exit 1
}
remote=/data/local/tmp/mmga-perf-hostpid-$$
adb -s "$adb_serial" push "$launcher" "$remote" >/dev/null
adb -s "$adb_serial" shell "chmod 755 $remote" >/dev/null
log=$project/build/perf/logs/panvk-$(date -u +%Y%m%dT%H%M%SZ).log
bundle_lib=$bundle/stage/usr/lib/aarch64-linux-gnu
envstr="env -i PATH=/usr/bin:/bin HOME=/tmp XDG_RUNTIME_DIR=$bundle/run VK_LOADER_LAYERS_DISABLE=~implicit~ LD_LIBRARY_PATH=$bundle_lib:$bundle/wayland-lib VK_DRIVER_FILES=$bundle/icd.json"
set +e
adb -s "$adb_serial" shell \
    "$remote --target-pid $target_pid --uid $uid --gid $gid --groups $groups --chdir $bundle/run -- /usr/bin/$envstr $bundle/compute-timing --expect panvk --warmup $warmup --frames $frames --timestamps $timestamps $options --dump $bundle/run/result.raw 2>&1" \
    | tee "$log"
status=${PIPESTATUS[0]}
set -e
if [[ $status -eq 0 ]]; then
    cp "$bundle/run/result.raw" "$project/build/perf/panvk-result.raw"
    printf 'panvk-log: %s\n' "$log"
else
    printf 'panvk run failed; log: %s\n' "$log" >&2
fi
printf 'bundle=%s\nremote=%s\n' "$bundle" "$remote"
printf 'cleanup: adb -s %s shell "rm -f %s"\n' "$adb_serial" "$remote"
exit "$status"
