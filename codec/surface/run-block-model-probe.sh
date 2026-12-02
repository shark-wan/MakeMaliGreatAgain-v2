#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077

if [[ $# != 5 ]]; then
    printf 'usage: %s PROBE.jar PROBE.so MAPPER_WORKER FIXTURE.mp4 NEW_EVIDENCE_DIR\n' "$0" >&2
    exit 64
fi
jar=$1
jni=$2
worker=$3
fixture=$4
evidence=$5
reference=${MMGA_BLOCK_YUV_REFERENCE:-}
gpu_socket=${MMGA_BLOCK_YV12_SOCKET:-}
storage_trace=${MMGA_BLOCK_STORAGE_TRACE:-0}
retain_yv12=${MMGA_BLOCK_RETAIN_YV12:-0}
require_full_crop=${MMGA_BLOCK_YV12_REQUIRE_FULL_CROP:-0}
fixture_crop=${MMGA_BLOCK_YV12_FIXTURE_RIGHT_CROP:-0}
serial=${ANDROID_SERIAL:?select the reserved device with ANDROID_SERIAL}
boot_id=${MMGA_BLOCK_BOOT_ID:?set the reserved boot ID}
color=${MMGA_BLOCK_COLOR:-0}
frames=${MMGA_BLOCK_FRAMES:-5}
adb_cmd=(adb -s "$serial")
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$here/../../scripts/opd2407-fault-boot.sh"
faults='CS_FATAL|CS_BUS_FAULT|GPU_SHAREABILITY_FAULT|fatal.*CSF|CSF.*(bus fault|fault|timeout)|KCPU.*(timeout|timed out)|FENCE_(SIGNAL|WAIT).*(timeout|timed out)|kernel BUG|Internal error'

fail() { printf 'run-block-model-probe: %s\n' "$*" >&2; exit 1; }
remote() { timeout -k 2s 12s "${adb_cmd[@]}" shell -n "$@"; }

[[ -s $jar && -s $jni && -s $worker && -s $fixture ]] || fail 'missing probe input'
if [[ -n $reference && ( ! -f $reference || ! -s $reference ) ]]; then
    fail 'missing packed yuv420p reference'
fi
[[ $boot_id =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] || fail 'invalid boot ID'
[[ $color == 0 || $color == 21 || $color == 0x7f420888 ]] || fail 'unsupported probe color request'
[[ $frames =~ ^([1-9]|[12][0-9]|30)$ ]] || fail 'expected 1 to 30 frames'
[[ $storage_trace == 0 || $storage_trace == 1 ]] || fail 'storage trace must be 0 or 1'
[[ $retain_yv12 == 0 || $retain_yv12 == 1 ]] || fail 'YV12 retention must be 0 or 1'
[[ $require_full_crop == 0 || ( $require_full_crop == 1 && -n $gpu_socket ) ]] ||
    fail 'full crop verification requires a YV12 socket'
[[ $fixture_crop == 0 || ( $fixture_crop == 1 && $require_full_crop == 1 && $frames == 30 ) ]] ||
    fail 'right-crop fixture requires full crop verification and 30 frames'
if [[ $retain_yv12 == 1 ]]; then
    [[ -n $reference && -z $gpu_socket && $frames -gt 3 ]] ||
        fail 'YV12 retention requires a packed reference, more than three frames and Android-only mode'
fi
gpu_env=
if [[ -n $gpu_socket ]]; then
    [[ -z $reference &&
       $gpu_socket =~ ^/proc/[1-9][0-9]+/root/tmp/mmga-yv12\.[[:alnum:]]{8}/socket$ ]] ||
        fail 'invalid Linux YV12 socket or incompatible probe options'
    gpu_env=" MMGA_BLOCK_YV12_SOCKET=$gpu_socket"
fi
if [[ $fixture_crop == 1 ]]; then
    fixture_hash=$(sha256sum -- "$fixture" | awk '{print $1}')
    [[ $fixture_hash == 5a155762aab14eff8ceb51abcdff9a5aa41caf11f25e3c148079c06ff8d2c6bf ]] ||
        fail 'right-crop fixture must match the reviewed SPS and chart'
fi
mkdir -- "$evidence" || fail 'evidence directory must be new'

[[ $(timeout -k 2s 12s "${adb_cmd[@]}" get-state) == device &&
   $(remote id -u) == 0 && $(remote getprop ro.product.model) == OPD2407 ]] ||
    fail 'ADB root shell on the reserved OPD2407 is required'
printf 'serial=%s\nmodel=OPD2407\nrequested_color=%s\nexpected_frames=%s\n' \
    "$serial" "$color" "$frames" > "$evidence/result.txt"

capture() {
    local phase=$1 actual_boot
    remote 'cat /proc/sys/kernel/random/boot_id' > "$evidence/boot-$phase.txt" || return 1
    actual_boot=$(<"$evidence/boot-$phase.txt")
    mmga_require_gpu_boot "$actual_boot" && [[ $actual_boot == "$boot_id" ]] || return 1
    remote dmesg > "$evidence/kernel-$phase.log" || return 1
    [[ -s $evidence/kernel-$phase.log ]] || return 1
    rg -i "$faults" "$evidence/kernel-$phase.log" > "$evidence/faults-$phase.txt" || [[ $? == 1 ]]
}
capture before && [[ ! -s $evidence/faults-before.txt ]] || fail 'kernel preflight failed'
remote 'test -x /system/bin/app_process64' || fail 'app_process64 unavailable'

run=$(remote 'mktemp -d /data/local/tmp/mmga-block-model.XXXXXXXX')
[[ $run =~ ^/data/local/tmp/mmga-block-model\.[[:alnum:]]{8}$ ]] || fail 'invalid Android staging path'
staged=(probe.jar probe.so mapper-worker fixture.mp4)
inputs=("$jar" "$jni" "$worker" "$fixture")
reference_arg=
if [[ -n $reference ]]; then
    staged+=(reference.yuv)
    inputs+=("$reference")
    reference_arg=" $run/reference.yuv"
fi
cleanup() {
    if remote "cd $run && rm -f -- ${staged[*]} && cd .. && rmdir -- $run" \
            > "$evidence/cleanup.log" 2>&1; then
        printf 'staging_cleanup=pass\n' >> "$evidence/result.txt"
    else
        printf 'staging_cleanup=fail path=%s\n' "$run" >> "$evidence/result.txt"
        return 1
    fi
}
trap 'status=$?; cleanup || status=1; exit "$status"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

sha256sum -- "${inputs[@]}" > "$evidence/inputs-host.sha256"
for i in "${!staged[@]}"; do
    timeout -k 2s 12s "${adb_cmd[@]}" push "${inputs[i]}" "$run/${staged[i]}"
done
remote "cd $run && chmod 0444 probe.jar && chmod 0555 mapper-worker && sha256sum ${staged[*]}" \
    > "$evidence/inputs-device.sha256"
diff -u <(awk '{print $1}' "$evidence/inputs-host.sha256") \
        <(awk '{print $1}' "$evidence/inputs-device.sha256") || fail 'device input checksum mismatch'
if [[ $fixture_crop == 1 ]]; then
    [[ $(awk '$2 == "fixture.mp4" {print $1}' "$evidence/inputs-device.sha256") == "$fixture_hash" ]] ||
        fail 'staged fixture differs from the reviewed SPS and chart'
fi

capture ready && [[ ! -s $evidence/faults-ready.txt ]] || fail 'kernel check before launch failed'
command="exec env CLASSPATH=$run/probe.jar$gpu_env MMGA_BLOCK_STORAGE_TRACE=$storage_trace MMGA_BLOCK_RETAIN_YV12=$retain_yv12 MMGA_BLOCK_YV12_REQUIRE_FULL_CROP=$require_full_crop MMGA_BLOCK_YV12_FIXTURE_RIGHT_CROP=$fixture_crop timeout -k 2s 25s /system/bin/app_process64 /system/bin org.mmga.codec.BlockModelProbe $run/probe.so $run/mapper-worker $run/fixture.mp4 c2.mtk.avc.decoder $color $frames$reference_arg"
printf '%s\n' "$command" > "$evidence/android-command.txt"
printf 'start_utc=%s\n' "$(date -u +%FT%TZ)" >> "$evidence/result.txt"
status=0
timeout -k 2s 32s "${adb_cmd[@]}" shell -n "$command" > "$evidence/probe.log" 2>&1 || status=$?
printf 'end_utc=%s\nprobe_exit=%d\n' "$(date -u +%FT%TZ)" "$status" >> "$evidence/result.txt"
capture after && [[ ! -s $evidence/faults-after.txt ]] || fail "kernel or boot changed: $evidence"
((status == 0)) || fail "probe exited $status: $evidence"

if [[ $storage_trace == 1 ]]; then
    probe_pid=$(sed -nE 's/^probe_pid=([1-9][0-9]*)$/\1/p' "$evidence/probe.log")
    [[ $probe_pid =~ ^[1-9][0-9]*$ ]] || fail 'missing logcat PID'
    mapfile -t inodes < <(sed -nE 's/^buffer frame=[0-9]+ dmabuf .* ino=([1-9][0-9]*)$/\1/p' \
        "$evidence/probe.log" | sort -un)
    ((${#inodes[@]} > 0)) || fail 'missing DMA-BUF inodes'
    poolmask=$(remote 'getprop debug.stagefright.c2-poolmask') || fail 'could not read Codec2 pool mask'
    printf 'c2_poolmask=%s\n' "$poolmask" > "$evidence/storage.txt"
    remote "logcat -d -v threadtime --pid=$probe_pid -s CCodecBufferChannel CCodec" > "$evidence/codec2.log"
    remote "if test -d /sys/kernel/dmabuf/buffers; then
        for inode in ${inodes[*]}; do
            if test -r /sys/kernel/dmabuf/buffers/\$inode/size; then state=present; else state=absent; fi
            printf 'dmabuf_post_codec ino=%s sysfs=%s\\n' \"\$inode\" \"\$state\"
        done
    else
        echo dmabuf_sysfs=unavailable
    fi" >> "$evidence/storage.txt"
fi

rg -qx 'mapper_worker=ready' "$evidence/probe.log" &&
    rg -q '^component=c2\.mtk\.avc\.decoder hardware=true ' "$evidence/probe.log" &&
    rg -qx "BLOCK_MODEL_RESULT=PASS submitted=$frames inspected=$frames eos=1" "$evidence/probe.log" ||
    fail "missing mapper worker, hardware or frame result: $evidence"
"$here/decode-mapper-log.py" "$evidence/probe.log" > "$evidence/mapper.json"
python3 - "$evidence/mapper.json" "$frames" <<'PY' || fail "incomplete frame metadata: $evidence"
import json
import sys

with open(sys.argv[1], encoding="utf-8") as log:
    data = json.load(log)
expected = {f"buffer frame={n}" for n in range(1, int(sys.argv[2]) + 1)}
sys.exit(set(data) != expected)
PY
if [[ $retain_yv12 == 1 ]]; then
    python3 "$here/check-retained-yv12.py" "$evidence/probe.log" "$evidence/mapper.json" "$reference" "$frames" \
        > "$evidence/retained.txt" || fail "retained YV12 verification failed: $evidence"
    printf 'retained_yv12=pass\n' >> "$evidence/result.txt"
elif [[ -n $reference ]]; then
    for ((frame = 1; frame <= frames; frame++)); do
        for plane in Y V U; do
            rg -qx "buffer frame=$frame pixels plane=$plane samples=[1-9][0-9]* mismatches=0 max_delta=0" \
                "$evidence/probe.log" || fail "missing matching $plane pixels for frame $frame: $evidence"
        done
    done
    printf 'reference_yuv420p=pass\n' >> "$evidence/result.txt"
fi
trap - EXIT
cleanup || fail "could not clean Android staging: $evidence"
printf 'BLOCK_MODEL_DEVICE_RESULT=PASS\n' | tee -a "$evidence/result.txt"
