#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail
export LC_ALL=C

if [[ $# != 4 ]]; then
    printf 'usage: %s CANDIDATE_FFMPEG SEEK_PROBE FIXTURE_DIR NEW_EVIDENCE_DIR\n' "$0" >&2
    exit 2
fi
ffmpeg=$(realpath -e -- "$1")
probe=$(realpath -e -- "$2")
fixture=$(realpath -e -- "$3")
socket=/run/mmga-vaapi/termux-va.sock
device=/dev/mali0
[[ -x $ffmpeg && -x $probe && -S $socket && -c $device ]]
socket_identity=$(stat -Lc '%d:%i:%u:%g:%a' "$socket")
mkdir -- "$4"
out=$(realpath -e -- "$4")
printf '%s\n' "$socket_identity" > "$out/socket.before"
dpkg-query -W ffmpeg mmga-vaapi > "$out/packages.txt"
sha256sum -- "$ffmpeg" "$probe" "$fixture"/{hevc-main10.mp4,chart.p010le,av1.mp4,av1.nv12} \
    > "$out/inputs.sha256"
printf '5c179bf502c496869d7da9c99a6f7566295826e80524d412d07b962595476ef8  %s\n' \
    "$fixture/chart.p010le" | sha256sum --strict -c -
[[ $(stat -Lc %s "$fixture/av1.nv12") == 737280 ]]
/usr/bin/ffmpeg -hide_banner -nostdin -loglevel error -xerror -c:v libdav1d \
    -i "$fixture/av1.mp4" -pix_fmt nv12 -f rawvideo "$out/av1-reference.nv12"
cmp "$fixture/av1.nv12" "$out/av1-reference.nv12"
for format in p010le nv12; do
    if [[ $format == p010le ]]; then
        source=$fixture/chart.p010le
        bytes=49152
    else
        source=$fixture/av1.nv12
        bytes=24576
    fi
    cat -- "$source" "$source" > "$out/seek-reference.$format"
    tail -c "$bytes" "$source" >> "$out/seek-reference.$format"
done

printf 'case\tcodec\ttransport\tthreads\texplicit_eos\tframes\tcli_seconds\tsha256\n' \
    | tee "$out/results.tsv"
status=0
run_case() {
    local codec=$1 transport=$2 action=$3 threads=$4 explicit=$5
    local shm=0 input reference format file elapsed=- frames=30 contexts=$explicit
    [[ $transport != shm ]] || shm=1
    case $codec in
        hevc) input=$fixture/hevc-main10.mp4 reference=$fixture/chart.p010le format=p010le ;;
        av1) input=$fixture/av1.mp4 reference=$fixture/av1.nv12 format=nv12 ;;
    esac
    file=$out/$codec-$transport-$action-$threads-$explicit
    local -a run=(env "MMGA_VA_EXPLICIT_EOS=$explicit" "TERMUX_VA_SHM_ON_CONTROL=$shm"
        "DMD_WANT_SHM=$shm" TERMUX_VA_HEVC_P010=1 DMD_VA_LOG=1 DMD_REORDER_DRAIN_IDLE_MS=5000
        DMD_AV1_DRAIN_IDLE_MS=5000 "MMGA_EOF_PROBE_THREADS=$threads" "MMGA_TEST_VA_DEVICE=$device"
        timeout -k 2s 18s mmga-vaapi "$socket")
    if [[ $action == cli ]]; then
        "${run[@]}" "$ffmpeg" -hide_banner -nostdin -nostats -loglevel verbose -benchmark -xerror \
            -vaapi_device "$device" -hwaccel vaapi -hwaccel_output_format vaapi \
            -c:v "$codec" -threads "$threads" -i "$input" -vf "hwdownload,format=$format" \
            -pix_fmt "$format" -c:v rawvideo -threads:v 1 -f rawvideo "$file.$format" \
            > "$file.log" 2>&1 || return 1
        elapsed=$(sed -nE 's/^bench:.* rtime=([0-9.]+)s.*/\1/p' "$file.log")
        [[ $elapsed =~ ^[0-9]+\.[0-9]+$ ]] || return 1
    else
        frames=61 contexts=2 reference=$out/seek-reference.$format
        "${run[@]}" "$probe" "$input" "$file.$format" 4 --seek-flush --hold-tail \
            > "$file.log" 2>&1 || return 1
        grep -Eq 'seek=flush .*status=0' "$file.log" || return 1
        grep -q 'reset_terminal_context old=' "$file.log" || return 1
        grep -q 'downloading_unsynced_old_surface=' "$file.log" || return 1
        grep -q 'checking_retained_old_surface=' "$file.log" || return 1
    fi
    cmp "$reference" "$file.$format" || return 1
    [[ $(grep -c 'explicit_eos context=' "$file.log" || true) == "$contexts" ]] || return 1
    if ((explicit)) && grep -Eq 'terminal.*idle=.*sending drain' "$file.log"; then
        return 1
    fi
    local digest
    digest=$(sha256sum "$file.$format") || return 1
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "${file##*/}" "$codec" "$transport" "$threads" \
        "$explicit" "$frames" "$elapsed" "${digest%% *}" | tee -a "$out/results.tsv"
}

for codec in hevc av1; do
    threads=1
    [[ $codec != hevc ]] || threads=4
    for transport in inline shm; do
        for action in cli seek; do
            enabled=(1)
            [[ $action != cli ]] || enabled=(0 1)
            for explicit in "${enabled[@]}"; do
                if ! run_case "$codec" "$transport" "$action" "$threads" "$explicit"; then
                    printf 'Failed %s %s %s threads=%s explicit=%s\n' \
                        "$codec" "$transport" "$action" "$threads" "$explicit" >&2
                    status=1
                fi
                stat -Lc '%d:%i:%u:%g:%a' "$socket" > "$out/socket.after"
                cmp "$out/socket.before" "$out/socket.after"
            done
        done
    done
done
exit "$status"
