#!/usr/bin/env bash
# Stage and run the Android-side probe. Requires MMGA_GPU_SLOT_ACK=1.
set -euo pipefail
project=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
adb_serial=${ANDROID_SERIAL:-127.0.0.1:5555}
frames=${MMGA_FRAMES:-10}
warmup=${MMGA_WARMUP:-2}
timestamps=${MMGA_TIMESTAMPS:-broad}
barrier=${MMGA_COMPUTE_BARRIER:-none}
dispatches=${MMGA_COMPUTE_DISPATCHES:-1}
workload=${MMGA_COMPUTE_WORKLOAD:-recurrence}
memory_type=${MMGA_COMPUTE_MEMORY_TYPE:-}
local_size=${MMGA_RECURRENCE_LOCAL_SIZE:-4}
[[ ${MMGA_GPU_SLOT_ACK:-0} == 1 ]] || {
    echo "run-arm-compute: GPU run refused without MMGA_GPU_SLOT_ACK=1" >&2
    exit 1
}
case $timestamps in
    broad|compute|per-dispatch|off) ;;
    *) echo "run-arm-compute: invalid MMGA_TIMESTAMPS" >&2; exit 1 ;;
esac
case $barrier in
    none|execution|memory) ;;
    *) echo "run-arm-compute: invalid MMGA_COMPUTE_BARRIER" >&2; exit 1 ;;
esac
case $workload in
    recurrence) build=$project/build/perf ;;
    vector-add|nonlinear) build=$project/build/perf/$workload ;;
    *) echo "run-arm-compute: unknown compute workload" >&2; exit 1 ;;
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
    *) echo "run-arm-compute: invalid recurrence workgroup size" >&2; exit 1 ;;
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
    { echo "run-arm-compute: invalid dispatch count or memory type" >&2; exit 1; }
options="--dispatches $dispatches --list-memory --barrier $barrier"
[[ -z $memory_type ]] || options+=" --memory-type $memory_type"
bin=$build/compute-timing-android
[[ -x $bin ]] || { echo "build first: scripts/run-compute-perf.sh build" >&2; exit 1; }
run=/data/local/tmp/mmga-perf-android-$(date -u +%Y%m%dT%H%M%SZ)-$$
mkdir -p "$project/build/perf/logs"
log=$project/build/perf/logs/arm-$(date -u +%Y%m%dT%H%M%SZ).log
remote_log=$run/result.log
adb -s "$adb_serial" shell "mkdir -p $run"
adb -s "$adb_serial" push "$bin" "$run/compute-timing" >/dev/null
adb -s "$adb_serial" shell "chmod 755 $run/compute-timing && $run/compute-timing --expect arm --warmup $warmup --frames $frames --timestamps $timestamps $options --dump $run/result.raw" | tee "$log"
adb -s "$adb_serial" pull "$run/result.raw" "$project/build/perf/arm-result.raw" >/dev/null
adb -s "$adb_serial" pull "$remote_log" "$project/build/perf/arm-result.log" >/dev/null 2>&1 || true
printf 'arm-log: %s\n' "$log"
printf 'cleanup: adb -s %s shell "rm -rf %s"\n' "$adb_serial" "$run"
