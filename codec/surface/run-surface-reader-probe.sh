#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
serial=${ADB_SERIAL:-127.0.0.1:5555}
component=${COMPONENT:-c2.mtk.avc.decoder}
mode=${MODE:-private}
run_dir=/data/local/tmp/mmga-media-mapper-20261125
stamp=$(date -u +%Y%m%dT%H%M%SZ)
work="$root/build/run-surface-$mode-$stamp"
mkdir -p "$work"
"$root/scripts/generate-avc-fixture.sh" "$work/avc-5.au.h264" | tee "$work/fixture.log"
"$root/surface/build-surface-reader-probe.sh" | tee "$work/build.log"
adb -s "$serial" shell "mkdir -p $run_dir"
adb -s "$serial" push "$root/build/surface-reader-probe" "$run_dir/surface-reader-probe" >/dev/null
adb -s "$serial" push "$work/avc-5.au.h264" "$run_dir/avc-5.au.h264" >/dev/null
set +e
adb -s "$serial" shell "chmod 755 $run_dir/surface-reader-probe && $run_dir/surface-reader-probe $run_dir/avc-5.au.h264 $component $mode" 2>&1 | tee "$work/probe.log"
rc=${PIPESTATUS[0]}
set -e
printf 'probe_rc=%s component=%s mode=%s log=%s\n' "$rc" "$component" "$mode" "$work/probe.log"
exit "$rc"
