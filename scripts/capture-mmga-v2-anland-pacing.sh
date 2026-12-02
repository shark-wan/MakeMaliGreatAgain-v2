#!/usr/bin/env bash
set -euo pipefail

usage() {
    printf 'Usage: %s [--serial HOST:PORT_OR_USB_SERIAL] [--wayland-buffer default|shm|dmabuf] CONTAINER TRACE_PROCESSOR NEW_EVIDENCE_DIR\n' "${0##*/}"
}

serial=127.0.0.1:5555
if [[ ${1:-} == --serial && $# -ge 2 ]]; then
    serial=$2
    shift 2
fi
buffer=default
if [[ ${1:-} == --wayland-buffer && $# -ge 2 ]]; then
    buffer=$2
    shift 2
fi
if [[ ${1:-} == --help ]]; then usage; exit; fi
case $buffer in default|shm|dmabuf) ;; *) usage >&2; exit 2;; esac
if (( $# != 3 )) || [[ ! $1 =~ ^[[:alnum:]][[:alnum:]_-]*$ ]]; then
    usage >&2
    exit 2
fi
container=$1
processor=$(realpath -e -- "$2")
[[ -x $processor ]]
out=$3
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
source "$repo/scripts/opd2407-fault-boot.sh"
umask 077
mkdir -- "$out"
requested_buffer=$buffer
timeout -k 2s 25s "$repo/scripts/mmga-v2-probe.sh" "$serial" >"$out/android.tsv"
cli=$(awk -F '\t' '$1 == "droidspaces_binary" {print $2}' "$out/android.tsv")
case "$cli" in
    /data/local/Droidspaces/bin/droidspaces|/data/local/droidspaces/bin/droidspaces) ;;
    *) printf '%s\n' 'Droidspaces CLI unavailable.' >&2; exit 1;;
esac
adb=(adb -s "$serial" shell -T)
remote_uid=$(timeout 8s "${adb[@]}" 'id -u')

device() {
    local limit=$1 command=$2
    if [[ ${remote_uid%$'\r'} != 0 ]]; then
        command="su -c '${command//\'/\'\\\'\'}'"
    fi
    timeout -k 2s "$limit" "${adb[@]}" "$command"
}

kwin_pid=
read_transport() {
    device 8s "$cli --name=$container --user=root --stdin run -- /bin/bash -s" \
        <"$repo/scripts/read-mmga-v2-desktop-transport.sh"
}
if [[ $requested_buffer == default ]]; then
    transport=$(read_transport)
    read -r buffer kwin_pid <<<"$transport"
    [[ $buffer =~ ^(default|shm|dmabuf)$ && $kwin_pid =~ ^[1-9][0-9]*$ ]]
fi
printf 'wayland_buffer=%s\nresolved_wayland_buffer=%s\nkwin_pid=%s\n' \
    "$requested_buffer" "$buffer" "$kwin_pid" >"$out/run.txt"

capture_layer() {
    local phase=$1 activity
    device 8s 'dumpsys window | grep mCurrentFocus' >"$out/foreground-$phase.txt" || return
    activity=$(sed -nE 's/^.* u[0-9]+ (com\.anland\.consumer(\.mali)?\/)(\.|com\.anland\.consumer\.)(Main|Secondary)Activity\}$/\4/p' \
        "$out/foreground-$phase.txt")
    [[ $activity == Main || $activity == Secondary ]] || return 1
    device 8s 'dumpsys SurfaceFlinger --list' >"$out/layers-$phase.txt" || return
    sed -nE "s/^(RequestedLayerState\\{)?(([[:xdigit:]]+ )?SurfaceView\\[com\\.anland\\.consumer(\\.mali)?\\/com\\.anland\\.consumer\\.${activity}Activity\\]\\(BLAST\\)#[0-9]+)([[:space:]].*|\\})?\$/\\2/p" \
        "$out/layers-$phase.txt"
}

boot=$(device 5s 'cat /proc/sys/kernel/random/boot_id')
target=$(device 5s "$cli --name=$container pid")
[[ $target =~ ^[1-9][0-9]*$ ]]
if ! layer=$(capture_layer before) || [[ -z $layer || $layer == *$'\n'* ]]; then
    printf '%s\n' 'Foreground Anland must have one SurfaceView BLAST layer.' >&2
    exit 1
fi
printf '%s\n' "$layer" >"$out/layer.txt"
device 7s 'perfetto --query' >"$out/perfetto-query.txt"
awk '$1 == "android.surfaceflinger.frame" {ready=1} END {exit !ready}' "$out/perfetto-query.txt"

stage=$(device 6s 'mktemp -d /data/misc/perfetto-traces/mmga-v2.XXXXXXXX')
[[ $stage =~ ^/data/misc/perfetto-traces/mmga-v2\.[[:alnum:]]{8}$ ]]
workload_job=
trace_pid=
cleanup() {
    local result=$?
    trap - EXIT
    if [[ -n $workload_job ]]; then
        kill "$workload_job" 2>/dev/null || :
        wait "$workload_job" 2>/dev/null || :
    fi
    if [[ -n $trace_pid ]]; then
        device 5s "if test -r /proc/$trace_pid/cmdline &&
            tr '\\000' '\\n' </proc/$trace_pid/cmdline | grep -Fxq $trace_path; then
            kill -TERM $trace_pid
        fi" || result=1
    fi
    device 8s "rm -r -- $stage" || result=1
    mmga_finish_gpu_guard || result=1
    printf 'Anland pacing evidence directory: %s\n' "$out" >&2
    exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trace_path=$stage/pacing.pftrace
mmga_start_gpu_guard "$serial" "$boot" "$out"
device 8s 'dumpsys display' >"$out/display-before.txt"
sed 's/^duration_ms: 11000$/duration_ms: 15000/' "$repo/perf/display/surfaceflinger-frame.pbtxt" \
    >"$out/perfetto-config.pbtxt"
started_trace=$(device 12s "perfetto --background-wait --txt -c - -o $trace_path" \
    <"$out/perfetto-config.pbtxt")
[[ $started_trace =~ ^[1-9][0-9]+$ ]]
trace_pid=$started_trace
printf '%s\n' "$trace_pid" >"$out/perfetto-pid.txt"
device 5s '/system/bin/sh -s' <<ANDROID
dumpsys SurfaceFlinger --latency-clear '$layer'
ANDROID

device 22s "$cli --name=$container --user=MMGA --stdin run -- /bin/bash -s -- $buffer" \
    >"$out/glmark2.txt" 2>&1 <<'GUEST' &
set -euo pipefail
set -a
source /etc/mmga/graphics.env
set +a
export LC_ALL=C XDG_RUNTIME_DIR=/run/mmga-droidspaces-desktop/wayland WAYLAND_DISPLAY=wayland-0
export MESA_LOADER_DRIVER_OVERRIDE=zink GALLIUM_DRIVER=zink
case $1 in
    shm) export PANVK_KBASE_DRI3=0 WAYLAND_DEBUG=client ;;
    dmabuf) export PANVK_KBASE_DRI3=1 WAYLAND_DEBUG=client ;;
esac
exec timeout -k 2s 17s stdbuf -oL -eL glmark2-wayland --fullscreen --frame-end swap \
    --benchmark build:use-vbo=true:duration=12.0
GUEST
workload_job=$!
sleep 8
mmga_check_gpu_guard
[[ $(capture_layer during) == "$layer" ]]
# Pass the quoted SurfaceFlinger layer through stdin to the Android shell.
device 8s '/system/bin/sh -s' >"$out/layer-latency.txt" <<ANDROID
dumpsys SurfaceFlinger --latency '$layer'
ANDROID
device 8s 'dumpsys display' >"$out/display-during.txt"
wait "$workload_job"
workload_job=
grep -Ei 'GL_RENDERER:[[:blank:]]+.*zink.*Mali' "$out/glmark2.txt"
grep -E 'FPS:[[:blank:]]*[1-9][0-9]*[[:blank:]]+FrameTime:' "$out/glmark2.txt"
if [[ $buffer != default ]]; then
    awk -v required="$buffer" -f "$repo/scripts/check-wayland-buffer-transport.awk" \
        "$out/glmark2.txt" >"$out/glmark2.buffers"
fi
for _ in {1..10}; do
    trace_command=$(device 4s "cat /proc/$trace_pid/cmdline 2>/dev/null | tr '\\000' ' '")
    [[ $trace_command == *"$trace_path"* ]] || break
    sleep 1
done
[[ $trace_command != *"$trace_path"* ]]
trace_pid=
if [[ $(device 5s 'cat /proc/sys/kernel/random/boot_id') != "$boot" ||
      $(device 5s "$cli --name=$container pid") != "$target" ]]; then
    printf '%s\n' 'Android boot or Droidspaces session changed during capture.' >&2
    exit 1
fi
if [[ $requested_buffer == default ]]; then [[ $(read_transport) == "$transport" ]]; fi
device 12s "cat $trace_path" >"$out/pacing.pftrace"
test -s "$out/pacing.pftrace"
python3 "$repo/scripts/summarize-surfaceflinger-latency.py" --min-frames 100 \
    "$out/layer-latency.txt" >"$out/pacing.tsv"
python3 "$repo/perf/display/summarize-frame-trace.py" "$processor" "$out/pacing.pftrace" \
    "$layer" "$out/layer-latency.txt" --allow-present-only \
    >"$out/matched.tsv" 2>"$out/frame-summary.txt"
cat "$out/frame-summary.txt"
