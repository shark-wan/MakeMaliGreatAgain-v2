#!/usr/bin/env bash
set -euo pipefail
umask 077
source "$(dirname -- "${BASH_SOURCE[0]}")/../../scripts/opd2407-fault-boot.sh"

if [[ $# != 3 ]]; then
    printf 'usage: ANDROID_SERIAL=SERIAL %s PROBE CHART.h264 NEW_EVIDENCE_DIR\n' "$0" >&2
    exit 64
fi
probe=$1
chart=$2
evidence=$3
serial=${ANDROID_SERIAL:?select the reserved Android device with ANDROID_SERIAL}
adb_cmd=(adb -s "$serial")
faults='CS_FATAL|CS_BUS_FAULT|GPU_SHAREABILITY_FAULT|fatal.*CSF|CSF.*(bus fault|fault|timeout)|KCPU.*(timeout|timed out)|FENCE_(SIGNAL|WAIT).*(timeout|timed out)|kernel BUG|Internal error'

fail() { printf 'run-ahb-gles-probe: %s\n' "$*" >&2; exit 1; }
[[ -f $probe && -x $probe && -s $chart ]] || fail 'probe or chart is missing'
mkdir -- "$evidence" || fail 'evidence directory must be new'
[[ $("${adb_cmd[@]}" get-state) == device ]] || fail 'Android device unavailable'
boot_id=$("${adb_cmd[@]}" shell -n cat /proc/sys/kernel/random/boot_id | tr -d '\r') || fail 'could not read Android boot'
mmga_require_gpu_boot "$boot_id" || exit 1
printf '%s\n' "$boot_id" > "$evidence/boot-id.txt"

capture_faults() {
    local name=$1
    [[ $("${adb_cmd[@]}" shell -n cat /proc/sys/kernel/random/boot_id | tr -d '\r') == "$boot_id" ]] || return 1
    "${adb_cmd[@]}" shell -n su -c dmesg > "$evidence/kernel-$name.log" || return 1
    [[ -s $evidence/kernel-$name.log ]] || return 1
    grep -Ei "$faults" "$evidence/kernel-$name.log" > "$evidence/faults-$name.txt" || [[ $? == 1 ]]
}

capture_faults before || fail "kernel preflight unavailable: $evidence"
[[ ! -s $evidence/faults-before.txt ]] || fail "existing GPU/kernel fault; no workload run: $evidence"
device_dir=$("${adb_cmd[@]}" shell -n mktemp -d /data/local/tmp/mmga-ahb-gles.XXXXXXXX | tr -d '\r')
[[ $device_dir =~ ^/data/local/tmp/mmga-ahb-gles\.[[:alnum:]]{8}$ ]] || fail 'unexpected Android staging path'
cleanup() {
    "${adb_cmd[@]}" shell -n "rm -f -- $device_dir/probe $device_dir/chart.h264; rmdir -- $device_dir" \
        > /dev/null 2>&1 || true
}
trap cleanup EXIT
"${adb_cmd[@]}" push "$probe" "$device_dir/probe"
"${adb_cmd[@]}" push "$chart" "$device_dir/chart.h264"
"${adb_cmd[@]}" shell -n chmod 0755 "$device_dir/probe"
sha256sum -- "$probe" "$chart" > "$evidence/inputs-host.sha256"
"${adb_cmd[@]}" shell -n "cd $device_dir && sha256sum probe chart.h264" > "$evidence/inputs-device.sha256"
diff -u <(awk '{print $1}' "$evidence/inputs-host.sha256") \
        <(awk '{print $1}' "$evidence/inputs-device.sha256") || fail 'device input checksum mismatch'

capture_faults ready || fail "kernel check before submission unavailable: $evidence"
[[ ! -s $evidence/faults-ready.txt ]] || fail "GPU/kernel fault before submission: $evidence"
status=0
printf 'start_utc=%s\n' "$(date -u +%FT%TZ)" > "$evidence/result.txt"
"${adb_cmd[@]}" shell -n su -c "timeout -k 2s 30s $device_dir/probe $device_dir/chart.h264 c2.mtk.avc.decoder private" \
    > "$evidence/probe.log" 2>&1 || status=$?
printf 'end_utc=%s\nprobe_exit=%d\n' "$(date -u +%FT%TZ)" "$status" >> "$evidence/result.txt"
capture_faults after || fail "kernel postflight unavailable: $evidence"
[[ ! -s $evidence/faults-after.txt ]] || fail "GPU/kernel fault after submission; stop further GPU testing: $evidence"
((status == 0)) || fail "probe failed (exit $status): $evidence"
grep -qx 'selected_component=c2.mtk.avc.decoder' "$evidence/probe.log" &&
    grep -q '^AHB_GLES renderer=.*Mali-G615' "$evidence/probe.log" &&
    grep -qx 'AHB_GLES_RESULT=PASS frames=5/5' "$evidence/probe.log" &&
    grep -q '^RESULT PASS mode=private images=5 pts=5/5 ' "$evidence/probe.log" &&
    awk '/^AHB_GLES frame=/ {samples++; if ($NF == "match=yes") matches++}
         END {exit !(samples == 20 && matches == 20)}' "$evidence/probe.log" ||
    fail "missing required hardware, PTS or pixel results: $evidence"
printf 'AHB_GLES_DEVICE_RESULT=PASS\n' | tee -a "$evidence/result.txt"
