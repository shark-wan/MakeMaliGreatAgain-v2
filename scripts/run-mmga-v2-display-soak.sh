#!/usr/bin/env bash
set -euo pipefail

usage() {
    printf 'Usage: %s [--serial HOST:PORT_OR_USB_SERIAL] [--wayland-buffer default|shm|dmabuf] CONTAINER SECONDS NEW_EVIDENCE_DIR\n' "${0##*/}"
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
if (( $# != 3 )) || [[ ! $1 =~ ^[[:alnum:]][[:alnum:]_-]*$ || ! $2 =~ ^[1-9][0-9]{1,2}$ ]] ||
        (( $2 < 30 || $2 > 900 )); then
    usage >&2
    exit 2
fi

container=$1 duration=$2 out=$3
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
source "$repo/scripts/opd2407-fault-boot.sh"
command -v ffmpeg >/dev/null
umask 077
mkdir -- "$out"
if [[ $serial == *:* ]]; then timeout 8s adb connect "$serial" >&2; fi
adb=(adb -s "$serial" shell -T)
remote_uid=$(timeout 8s "${adb[@]}" 'id -u')
device() {
    local limit=$1 command=$2
    if [[ ${remote_uid%$'\r'} != 0 ]]; then
        command="su -c '${command//\'/\'\\\'\'}'"
    fi
    timeout -k 2s "$limit" "${adb[@]}" "$command"
}

cli=$(device 8s 'for path in /data/local/Droidspaces/bin/droidspaces /data/local/droidspaces/bin/droidspaces; do
    if test -x "$path"; then printf "%s\n" "$path"; break; fi
done')
case $cli in
    /data/local/Droidspaces/bin/droidspaces|/data/local/droidspaces/bin/droidspaces) ;;
    *) printf 'Droidspaces CLI unavailable.\n' >&2; exit 1;;
esac
boot=$(device 5s 'cat /proc/sys/kernel/random/boot_id')
pid=$(device 5s "$cli --name=$container pid")
[[ $pid =~ ^[1-9][0-9]*$ ]]
requested_buffer=$buffer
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
printf 'container=%s\nandroid_boot=%s\ncontainer_pid=%s\nduration_s=%s\nwayland_buffer=%s\nresolved_wayland_buffer=%s\nkwin_pid=%s\n' \
    "$container" "$boot" "$pid" "$duration" "$requested_buffer" "$buffer" "$kwin_pid" >"$out/run.txt"

gles_job=
vk_job=
cleanup() {
    local result=$? job
    trap - EXIT
    for job in "$gles_job" "$vk_job"; do
        [[ -n $job ]] || continue
        kill "$job" 2>/dev/null || :
        wait "$job" 2>/dev/null || :
    done
    mmga_finish_gpu_guard || result=1
    printf 'Display soak evidence directory: %s\n' "$out" >&2
    exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mmga_start_gpu_guard "$serial" "$boot" "$out"

device 8s 'dumpsys window | grep mCurrentFocus' >"$out/foreground-before.txt"
grep -Eq 'com\.anland\.consumer(\.mali)?/(\.|com\.anland\.consumer\.)(Main|Secondary)Activity\}' "$out/foreground-before.txt"
printf 'image\tvisible_cells\ttotal_cells\n' >"$out/desktop-pixels.tsv"
check_desktop_image() {
    local name=$1
    timeout 8s adb -s "$serial" exec-out screencap -p >"$out/$name.png" || return
    python3 "$repo/scripts/check-mmga-v2-desktop-image.py" "$out/$name.png" >>"$out/desktop-pixels.tsv"
}
check_desktop_image before
guest_script=$out/client.sh
cat >"$guest_script" <<'GUEST'
set -euo pipefail
set -a
source /etc/mmga/graphics.env
set +a
export LC_ALL=C XDG_RUNTIME_DIR=/run/mmga-droidspaces-desktop/wayland WAYLAND_DISPLAY=wayland-0
export MESA_LOADER_DRIVER_OVERRIDE=zink GALLIUM_DRIVER=zink WAYLAND_DEBUG=client
case $3 in
    shm) export PANVK_KBASE_DRI3=0 ;;
    dmabuf) export PANVK_KBASE_DRI3=1 ;;
esac
test -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY"
test "$(id -un)" = MMGA
case $1 in
    zink)
        exec timeout -k 2s "$(($2 + 12))" glmark2-wayland --size 480x360 --frame-end swap \
            --benchmark "build:use-vbo=true:duration=$2"
        ;;
    vulkan)
        rc=0
        timeout -k 2s "$2" stdbuf -oL -eL vkcube --wsi wayland --width 480 --height 360 --suppress_popups || rc=$?
        test "$rc" = 124
        ;;
esac
GUEST

device "$((duration + 20))s" "$cli --name=$container --user=MMGA --stdin run -- /bin/bash -s -- zink $duration $buffer" \
    <"$guest_script" >"$out/zink.log" 2>&1 &
gles_job=$!
device "$((duration + 20))s" "$cli --name=$container --user=MMGA --stdin run -- /bin/bash -s -- vulkan $duration $buffer" \
    <"$guest_script" >"$out/vulkan.log" 2>&1 &
vk_job=$!

sleep "$((duration / 2))"
mmga_check_gpu_guard
kill -0 "$gles_job" "$vk_job"
midpoint_result=0
check_desktop_image midpoint || midpoint_result=$?
wait "$vk_job"
vk_job=
wait "$gles_job"
gles_job=
device 8s 'dumpsys window | grep mCurrentFocus' >"$out/foreground-after.txt"
cmp "$out/foreground-before.txt" "$out/foreground-after.txt"
after_result=0
check_desktop_image after || after_result=$?
[[ $(device 5s 'cat /proc/sys/kernel/random/boot_id') == "$boot" &&
   $(device 5s "$cli --name=$container pid") == "$pid" ]]
if [[ $requested_buffer == default ]]; then [[ $(read_transport) == "$transport" ]]; fi
mmga_check_gpu_guard

grep -Ei 'GL_RENDERER:[[:blank:]]+.*zink.*Mali' "$out/zink.log"
grep -E 'Selected GPU [0-9]+: Mali-' "$out/vulkan.log"
for client in zink vulkan; do
    awk -v required="$buffer" -f "$repo/scripts/check-wayland-buffer-transport.awk" \
        "$out/$client.log" >"$out/$client.buffers"
    awk -v duration="$duration" -v clock=1 -f "$repo/scripts/summarize-wayland-buffer-commits.awk" \
        "$out/$client.log" >"$out/$client.commits"
done
awk -F= -v required="$((duration - 10))" '
    $1 == "clock_period_s" { period[FILENAME] = $2 + 0 }
    $1 == "first_commit_clock_s" { start[FILENAME] = $2 + 0 }
    $1 == "last_commit_clock_s" { end[FILENAME] = $2 + 0 }
    END {
        a = ARGV[1]; b = ARGV[2]
        if (!(a in start && a in end && b in start && b in end) ||
                !period[a] || period[a] != period[b]) exit 1
        delta = start[b] - start[a]
        shift = delta < -period[a] / 2 ? period[a] : (delta > period[a] / 2 ? -period[a] : 0)
        first = start[a] > start[b] + shift ? start[a] : start[b] + shift
        last = end[a] < end[b] + shift ? end[a] : end[b] + shift
        printf "concurrent_wayland_span_s=%.6f\n", last - first
        exit last - first < required
    }
' "$out/zink.commits" "$out/vulkan.commits" | tee "$out/overlap.txt"
mmga_finish_gpu_guard
(( midpoint_result == 0 && after_result == 0 ))
printf 'MMGA v2 concurrent Wayland display soak passed.\n'
