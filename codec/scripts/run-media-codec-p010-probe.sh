#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
export LC_ALL=C
umask 077

if [[ $# != 3 ]]; then
    printf 'usage: %s PROBE.jar FIXTURE_DIRECTORY NEW_EVIDENCE_DIRECTORY\n' "$0" >&2
    exit 64
fi
jar=$1
fixtures=$2
evidence=$3
serial=${ANDROID_SERIAL:?select the reserved OPD2407 device}
boot_id=${MMGA_P010_BOOT_ID:?set the reserved OPD2407 boot ID}
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$here/../../scripts/opd2407-fault-boot.sh"
adb_cmd=(adb -s "$serial")
faults='CS_FATAL|CS_BUS_FAULT|GPU_SHAREABILITY_FAULT|fatal.*CSF|CSF.*(bus fault|fault|timeout)|KCPU.*(timeout|timed out)|FENCE_(SIGNAL|WAIT).*(timeout|timed out)|kernel BUG|Internal error'
files=(hevc-main10.mp4 vp9-profile2.webm av1-main10.mp4)
mimes=(video/hevc video/x-vnd.on2.vp9 video/av01)
decoders=(c2.mtk.hevc.decoder c2.mtk.vp9.decoder c2.mtk.av1.decoder)

fail() { printf 'run-media-codec-p010-probe: %s\n' "$*" >&2; exit 1; }
adb_io() { timeout -k 2s 12s "${adb_cmd[@]}" "$@"; }
remote() { adb_io shell -n "$@"; }

[[ -s $jar && -s $fixtures/SHA256SUMS ]] || fail 'missing JAR or fixture manifest'
mmga_require_gpu_boot "$boot_id" || fail 'invalid or quarantined boot ID'
mkdir -- "$evidence"
printf 'codec\tmode\tdecoder\tprobe_exit\tverification\n' > "$evidence/matrix.tsv"
(
    cd -- "$fixtures"
    sha256sum -- chart.p010le "${files[@]}"
) > "$evidence/fixtures.sha256"
diff -u "$evidence/fixtures.sha256" <(
    awk '$2 == "chart.p010le" || $2 == "hevc-main10.mp4" || $2 == "vp9-profile2.webm" ||
        $2 == "av1-main10.mp4" {print}' "$fixtures/SHA256SUMS"
) || fail 'local fixture checksum mismatch'
for file in "${files[@]}"; do
    ffprobe -v error -select_streams v:0 -show_entries stream=time_base,width,height:frame=pts \
        -of json "$fixtures/$file" > "$evidence/${file%.*}.pts.json"
done

[[ $(adb_io get-state) == device && $(remote id -u) == 0 &&
   $(remote getprop ro.product.model) == OPD2407 ]] || fail 'ADB root OPD2407 shell required'

capture() {
    local phase=$1 actual
    actual=$(remote 'cat /proc/sys/kernel/random/boot_id') || return 1
    printf '%s\n' "$actual" > "$evidence/boot-$phase.txt"
    mmga_require_gpu_boot "$actual" && [[ $actual == "$boot_id" ]] || return 1
    remote dmesg > "$evidence/kernel-$phase.log" || return 1
    [[ -s $evidence/kernel-$phase.log ]] || return 1
    rg -i "$faults" "$evidence/kernel-$phase.log" > "$evidence/faults-$phase.txt" || [[ $? == 1 ]]
}

printf 'serial=%s\nmodel=OPD2407\nstarted_utc=%s\n' "$serial" "$(date -u +%FT%TZ)" > "$evidence/result.txt"
capture before && [[ ! -s $evidence/faults-before.txt ]] || fail 'kernel preflight failed'
remote 'test -x /system/bin/app_process64' || fail 'app_process64 unavailable'
stage=$(remote 'mktemp -d /data/local/tmp/mmga-p010.XXXXXXXX')
[[ $stage =~ ^/data/local/tmp/mmga-p010\.[[:alnum:]]{8}$ ]] || fail 'invalid Android staging path'

cleanup() {
    local current
    current=$(remote 'cat /proc/sys/kernel/random/boot_id') || return 1
    [[ $current == "$boot_id" ]] || return 1
    remote "cd $stage && rm -f -- probe.jar ${files[*]} frame.p010le && cd .. && rmdir -- $stage"
}
finish() {
    local status=$?
    if cleanup > "$evidence/cleanup.log" 2>&1; then
        printf 'staging_cleanup=pass\n' >> "$evidence/result.txt"
    else
        printf 'staging_cleanup=fail path=%s\n' "$stage" >> "$evidence/result.txt"
        status=1
    fi
    printf 'ended_utc=%s\nrunner_exit=%d\n' "$(date -u +%FT%TZ)" "$status" >> "$evidence/result.txt"
    exit "$status"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

adb_io push "$jar" "$stage/probe.jar" > "$evidence/staging.log"
for file in "${files[@]}"; do
    adb_io push "$fixtures/$file" "$stage/$file" >> "$evidence/staging.log"
done
remote "cd $stage && chmod 0444 probe.jar && sha256sum probe.jar ${files[*]}" > "$evidence/android.sha256"
sha256sum -- "$jar" > "$evidence/probe.sha256"
diff -u <(awk '{print $1}' "$evidence/probe.sha256" <(tail -n +2 "$evidence/fixtures.sha256")) \
    <(awk '{print $1}' "$evidence/android.sha256") || fail 'device input checksum mismatch'
capture ready && [[ ! -s $evidence/faults-ready.txt ]] || fail 'kernel check before launch failed'

matrix_status=0
for i in "${!files[@]}"; do
    file=${files[i]}
    codec=${file%.*}
    decoder=${decoders[i]}
    for mode in p010 default; do
        trial=$codec-$mode
        path=$evidence/$trial
        [[ $(remote 'cat /proc/sys/kernel/random/boot_id') == "$boot_id" ]] || fail 'boot changed'
        remote "rm -f -- $stage/frame.p010le" || fail 'could not clear staged output'
        command="exec env CLASSPATH=$stage/probe.jar timeout -k 2s 24s /system/bin/app_process64 /system/bin org.mmga.codec.MediaCodecP010Probe $stage/$file ${mimes[i]} $decoder $mode $stage/frame.p010le"
        printf '%s\n' "$command" > "$path.command.txt"
        status=0
        timeout -k 2s 30s "${adb_cmd[@]}" shell -n "$command" > "$path.log" 2>&1 || status=$?
        result=error
        if [[ $status == 0 ]] && adb_io pull "$stage/frame.p010le" "$path.p010le" > "$path.pull.log" 2>&1; then
            if python3 "$here/check-media-codec-p010.py" "$evidence/$codec.pts.json" \
                    "$fixtures/chart.p010le" "$path.log" "$path.p010le" "$decoder" "$mode" \
                    > "$path.verification.txt"; then
                result=pass
            else
                result=$(sed -n 's/^verification=//p' "$path.verification.txt")
                result=${result:-error}
            fi
        elif [[ $status == 2 ]]; then
            result=$(sed -nE 's/^P010_PROBE_RESULT=(unsupported-decoder|unsupported-config)$/\1/p' "$path.log")
            result=${result:-error}
        elif [[ $status == 124 || $status == 137 ]]; then
            result=timeout
        fi
        printf '%s\t%s\t%s\t%d\t%s\n' "$codec" "$mode" "$decoder" "$status" "$result" \
            | tee -a "$evidence/matrix.tsv"
        capture "$trial" && [[ ! -s $evidence/faults-$trial.txt ]] || fail "kernel or boot changed at $trial"
        if [[ $mode == p010 && $result != pass || $result == error || $result == timeout ]]; then
            matrix_status=1
        fi
    done
done
exit "$matrix_status"
