#!/usr/bin/env bash
# Stage and run the Android-side probe. Requires MMGA_GPU_SLOT_ACK=1.
set -euo pipefail
project=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
source "$project/scripts/compute-options.sh"
mmga_compute_run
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
