#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
if (( $# < 5 || $# > 7 )); then
    printf 'usage: %s FFMPEG_EOS_BUILD MESA_VA_BUILD ARM64_SYSROOT HEVC_FIXTURE_DIR NEW_OUTPUT_DIR [VA_DRIVER_WITHOUT_EOS_DIR [VA_DRIVER_WITH_UNIMPLEMENTED_EOS_DIR]]\n' "$0" >&2
    exit 2
fi
candidate=$(realpath -e -- "$1")
mesa=$(realpath -e -- "$2")
sysroot=$(realpath -e -- "$3")
fixture=$(realpath -e -- "$4")
mkdir -- "$5"
out=$(realpath -e -- "$5")
device=${MMGA_TEST_VA_DEVICE:-/dev/dri/renderD128}
lib=$mesa/stage/usr/lib/aarch64-linux-gnu
ffmpeg=$candidate/cross/ffmpeg
probe=$candidate/probe-decode-eof
compat_driver_dir=
unimplemented_driver_dir=
if (( $# >= 6 )); then
    compat_driver_dir=$(realpath -e -- "$6")
    exports=$(readelf --dyn-syms --wide "$compat_driver_dir/termuxva_drv_video.so")
    if [[ $exports != *' __vaDriverInit_'* || $exports == *' mmgaVaDecodeEndOfStreamV1'* ]]; then
        printf 'compatibility driver must export VA init and omit mmgaVaDecodeEndOfStreamV1\n' >&2
        exit 2
    fi
fi
if (( $# == 7 )); then
    unimplemented_driver_dir=$(realpath -e -- "$7")
    exports=$(readelf --dyn-syms --wide "$unimplemented_driver_dir/termuxva_drv_video.so")
    if [[ $exports != *' __vaDriverInit_'* || $exports != *' mmgaVaDecodeEndOfStreamV1'* ]]; then
        printf 'unimplemented control driver must export VA init and mmgaVaDecodeEndOfStreamV1\n' >&2
        exit 2
    fi
fi

(cd -- "$fixture" && sha256sum --check --strict SHA256SUMS)
native=(ffmpeg -hide_banner -nostdin -v error -xerror)
"${native[@]}" -i "$fixture/hevc-main10.mp4" -map 0:v:0 -c:v copy \
    -bsf:v hevc_mp4toannexb -f hevc "$out/hevc-main10.hevc"
"${native[@]}" -f lavfi -i 'testsrc2=size=128x128:rate=30:duration=1' \
    -c:v libaom-av1 -cpu-used 8 -threads 1 -g 30 -lag-in-frames 0 -auto-alt-ref 0 -an "$out/av1.mp4"
"${native[@]}" -c:v libdav1d -i "$out/av1.mp4" -pix_fmt nv12 -f rawvideo "$out/av1.nv12"

hevc_reference=$fixture/chart.p010le
av1_reference=$out/av1.nv12
cat "$hevc_reference" "$hevc_reference" > "$out/hevc-main10-seek.p010le"
tail -c 49152 "$hevc_reference" >> "$out/hevc-main10-seek.p010le"
cat "$av1_reference" "$av1_reference" > "$out/av1-seek.nv12"
tail -c 24576 "$av1_reference" >> "$out/av1-seek.nv12"
sha256sum "$fixture/hevc-main10.mp4" "$out/hevc-main10.hevc" "$out/av1.mp4" \
    "$hevc_reference" "$av1_reference" "$lib/dri/termuxva_drv_video.so" \
    "$lib/libtva_drm_shim_wayland.so" "$ffmpeg" "$probe" > "$out/inputs.sha256"
for control in "$compat_driver_dir" "$unimplemented_driver_dir"; do
    [[ -z $control ]] || sha256sum "$control/termuxva_drv_video.so" >> "$out/inputs.sha256"
done

scratch=$(mktemp -d /tmp/mmga-va-eos.XXXXXXXX)
mock_pid=
cleanup() {
    if [[ -n $mock_pid ]]; then
        kill "$mock_pid" 2>/dev/null || true
        wait "$mock_pid" 2>/dev/null || true
    fi
    find "$scratch" -depth -delete
}
trap cleanup EXIT
qemu=(qemu-aarch64 -L "$sysroot" -E LIBVA_DRIVER_NAME=termuxva
      -E TERMUX_VA_BRIDGE=1 -E TERMUX_VA_GPU_BACKEND=sw -E TERMUX_VA_HEVC_P010=1 -E DMD_VA_LOG=1
      -E DMD_REORDER_DRAIN_IDLE_MS=5000 -E DMD_AV1_DRAIN_IDLE_MS=5000
      -E "LD_PRELOAD=$lib/libtva_drm_shim_wayland.so" -E "MMGA_TEST_VA_DEVICE=$device")

printf 'case\tcodec\ttransport\tthreads\teos\tframes\tdrains\tlast_unit_to_drain_ms\tsha256\n' \
    | tee "$out/results.tsv"

run_case() {
    local name=$1 codec=$2 mode=$3 threads=$4 explicit=$5 action=$6
    local input reference format decoder shm=0 sessions=1 frame_count=30 expected_reset=0
    local driver_dir=$lib/dri expected_explicit=$explicit pause_ms=${7:-0}
    local output endpoint digest delays mock_reference
    case $codec in
        hevc-main10)
            input=$out/hevc-main10.hevc
            reference=$hevc_reference
            format=p010le decoder=hevc
            ;;
        av1)
            input=$out/av1.mp4
            reference=$av1_reference
            format=nv12 decoder=av1
            ;;
    esac
    mock_reference=$reference
    [[ $mode != shm ]] || shm=1
    case $action in
        seek-*)
            sessions=2 frame_count=61
            reference=$out/$codec-seek.$format
            [[ $codec != hevc-main10 ]] || input=$fixture/hevc-main10.mp4
            [[ $action != seek-flush ]] || expected_reset=1
            ;;
        pause)
            [[ $codec != hevc-main10 ]] || input=$fixture/hevc-main10.mp4
            ;;
        compat)
            driver_dir=$compat_driver_dir expected_explicit=0
            ;;
        unimplemented)
            driver_dir=$unimplemented_driver_dir expected_explicit=0
            ;;
    esac
    output=$out/$name.$format
    endpoint=$scratch/current.sock
    timeout -k 1s 24s python3 "$root/vaapi/tests/mock-p010-daemon.py" "$endpoint" \
        "$mock_reference" \
        "$mode" --codec "$codec" --drain-tail 2 --sessions "$sessions" > "$out/$name.mock.log" 2>&1 &
    mock_pid=$!
    for _ in {1..100}; do
        [[ ! -S $endpoint ]] || break
        sleep 0.02
    done
    [[ -S $endpoint ]]
    local -a run=(timeout -k 1s 21s "${qemu[@]}" -E "TERMUX_VA_SOCKET=$endpoint"
        -E "LIBVA_DRIVERS_PATH=$driver_dir" -E "TERMUX_VA_SHM_ON_CONTROL=$shm" -E "DMD_WANT_SHM=$shm"
        -E "MMGA_VA_EXPLICIT_EOS=$explicit")
    if [[ $action == cli || $action == compat || $action == unimplemented ]]; then
        "${run[@]}" "$ffmpeg" -hide_banner -nostdin -nostats -loglevel verbose -xerror \
            -vaapi_device "$device" -hwaccel vaapi -hwaccel_output_format vaapi \
            -c:v "$decoder" -threads "$threads" -i "$input" -vf "hwdownload,format=$format" \
            -pix_fmt "$format" -c:v rawvideo -threads:v 1 -f rawvideo "$output" \
            > "$out/$name.client.log" 2>&1
    elif [[ $action == pause ]]; then
        "${run[@]}" -E "MMGA_EOF_PROBE_THREADS=$threads" "$probe" "$input" "$output" 4 \
            8 "$pause_ms" > "$out/$name.client.log" 2>&1
    else
        "${run[@]}" -E "MMGA_EOF_PROBE_THREADS=$threads" "$probe" "$input" "$output" 4 \
            "--$action" --hold-tail > "$out/$name.client.log" 2>&1
    fi
    wait "$mock_pid"
    mock_pid=
    unlink "$endpoint"
    cmp "$reference" "$output"
    local -a context_ids
    mapfile -t context_ids < <(sed -nE 's/.*explicit_eos context=([0-9]+).*/\1/p' "$out/$name.client.log")
    [[ ${#context_ids[@]} == "$((expected_explicit * sessions))" ]]
    if [[ $action == pause ]]; then
        awk -v duration="$pause_ms" '
            index($0, "pause_begin packets=8 duration_ms=" duration) { begin = NR }
            /pause_end packets=8$/ { resumed = NR }
            /explicit_eos context=/ { eos = NR }
            END { exit !(begin && begin < resumed && resumed < eos) }
        ' "$out/$name.client.log"
    elif [[ $action == compat || $action == unimplemented ]]; then
        grep -Fq "Trying to open $driver_dir/termuxva_drv_video.so" "$out/$name.client.log"
        if [[ $action == unimplemented ]]; then
            grep -Eq 'eos fixture: context=[0-9]+ status=VA_STATUS_ERROR_UNIMPLEMENTED$' "$out/$name.client.log"
        fi
    fi
    if ((sessions == 2)); then
        [[ ${context_ids[0]} != "${context_ids[1]}" ]]
        grep -q "seek=${action#seek-} .* status=0" "$out/$name.client.log"
        grep -q 'downloading_unsynced_old_surface=' "$out/$name.client.log"
        grep -q 'checking_retained_old_surface=' "$out/$name.client.log"
    fi
    if ((expected_reset)); then
        grep -Eq "reset_terminal_context old=${context_ids[0]} new=${context_ids[1]}$" "$out/$name.client.log"
    fi
    if ((expected_explicit)); then
        if grep -Eq 'terminal.*idle=.*sending drain' "$out/$name.client.log"; then
            printf '%s reached the idle fallback with explicit EOS enabled\n' "$name" >&2
            return 1
        fi
    else
        grep -Eq 'terminal.*idle=.*sending drain' "$out/$name.client.log"
    fi
    [[ $(grep -Fxc 'frames=30 drains=1' "$out/$name.mock.log") == "$sessions" ]]
    delays=$(sed -n 's/^drain_after=30 delay_ms=//p' "$out/$name.mock.log" | paste -sd ,)
    [[ -n $delays ]]
    digest=$(sha256sum "$output")
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$name" "$codec" "$mode" "$threads" "$explicit" "$frame_count" "$sessions" "$delays" "${digest%% *}" \
        | tee -a "$out/results.tsv"
}

run_case hevc-inline-idle hevc-main10 inline 1 0 cli
run_case hevc-shm-idle hevc-main10 shm 4 0 cli
for threads in 1 2 4 0; do
    run_case "hevc-inline-eos-$threads" hevc-main10 inline "$threads" 1 cli
    run_case "hevc-inline-flush-$threads" hevc-main10 inline "$threads" 1 seek-flush
done
run_case hevc-shm-eos-4 hevc-main10 shm 4 1 cli
run_case hevc-shm-flush-4 hevc-main10 shm 4 1 seek-flush
run_case hevc-inline-reopen-4 hevc-main10 inline 4 1 seek-reopen
run_case av1-inline-idle av1 inline 1 0 cli
for transport in inline shm; do
    run_case "av1-$transport-eos" av1 "$transport" 1 1 cli
    run_case "av1-$transport-flush" av1 "$transport" 1 1 seek-flush
done
run_case hevc-inline-pause-250 hevc-main10 inline 4 1 pause 250
run_case hevc-shm-pause-1000 hevc-main10 shm 4 1 pause 1000
run_case av1-inline-pause-250 av1 inline 1 1 pause 250
run_case av1-shm-pause-1000 av1 shm 1 1 pause 1000
if [[ -n $compat_driver_dir ]]; then
    run_case hevc-inline-no-symbol hevc-main10 inline 4 1 compat
    run_case av1-shm-no-symbol av1 shm 1 1 compat
fi
if [[ -n $unimplemented_driver_dir ]]; then
    run_case hevc-inline-unimplemented hevc-main10 inline 4 1 unimplemented
    run_case av1-shm-unimplemented av1 shm 1 1 unimplemented
fi
