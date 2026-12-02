#!/usr/bin/env bash
set -euo pipefail

usage() {
    printf 'Usage: %s [--serial ADB_SERIAL] CONTAINER audio NEW_EVIDENCE_DIR\n       %s [--serial ADB_SERIAL] CONTAINER mpv AVC_MP4 NEW_EVIDENCE_DIR\n' "${0##*/}" "${0##*/}"
}

serial=127.0.0.1:5555
if [[ ${1:-} == --serial && $# -ge 2 ]]; then serial=$2; shift 2; fi
if [[ ${1:-} == --help ]]; then usage; exit; fi
if (( $# < 3 || $# > 4 )) || [[ ! $1 =~ ^[[:alnum:]][[:alnum:]_-]*$ ]]; then usage >&2; exit 2; fi
container=$1 mode=$2 out=${!#}
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
source "$repo/scripts/opd2407-fault-boot.sh"
case $mode in
    audio)
        (( $# == 3 )) || { usage >&2; exit 2; }
        input=$repo/codec/scripts/run-v2-anland-audio.py
        ;;
    mpv)
        (( $# == 4 )) && [[ -f $3 && -s $3 ]] || { usage >&2; exit 2; }
        input=$3
        video=$(ffprobe -v error -select_streams v:0 -count_frames \
            -show_entries stream=codec_name,pix_fmt,nb_read_frames:format=format_name -of default=nw=1 -- "$input")
        if ! grep -qx 'codec_name=h264' <<<"$video" || ! grep -qx 'pix_fmt=yuv420p' <<<"$video" ||
           ! grep -qx 'nb_read_frames=300' <<<"$video" || ! grep -Eq '^format_name=(.*,)?mp4(,.*)?$' <<<"$video"; then
            printf 'Expected a 300-frame H.264 yuv420p MP4 fixture. FFprobe reported:\n%s\n' "$video" >&2
            exit 2
        fi
        ;;
    *) usage >&2; exit 2;;
esac

umask 077
mkdir -- "$out"
if [[ $serial == *:* ]]; then timeout 8s adb connect "$serial" >&2; fi
adb=(adb -s "$serial" shell -T)
remote_uid=$(timeout 8s "${adb[@]}" 'id -u')
device() {
    local limit=$1 command=$2
    if [[ ${remote_uid%$'\r'} != 0 ]]; then command="su -c '$command'"; fi
    timeout -k 2s "$limit" "${adb[@]}" "$command"
}

cli=$(device 8s 'for path in /data/local/Droidspaces/bin/droidspaces /data/local/droidspaces/bin/droidspaces; do
    if test -x "$path"; then printf "%s\n" "$path"; break; fi
done')
case $cli in
    /data/local/Droidspaces/bin/droidspaces|/data/local/droidspaces/bin/droidspaces) ;;
    *) printf 'Droidspaces CLI unavailable.\n' >&2; exit 1;;
esac
[[ $(device 5s 'getprop ro.product.model') == OPD2407 ]] || {
    printf 'This desktop media check is qualified for OPD2407.\n' >&2
    exit 1
}
guest() { device "$1" "$cli --name=$container --user=root --stdin run -- /bin/bash -s -- ${2:-}"; }
read_transport() { guest 8s <"$repo/scripts/read-mmga-v2-desktop-transport.sh"; }
boot=$(device 5s 'cat /proc/sys/kernel/random/boot_id')
mmga_require_gpu_boot "$boot"
pid=$(device 5s "$cli --name=$container pid")
[[ $pid =~ ^[1-9][0-9]*$ && $pid != 1 ]]
same_session() {
    [[ $(device 5s 'cat /proc/sys/kernel/random/boot_id') == "$boot" &&
       $(device 5s "$cli --name=$container pid") == "$pid" ]]
}
focus() {
    device 8s 'dumpsys window | grep mCurrentFocus' |
        grep -E 'com\.anland\.consumer(\.mali)?/(\.|com\.anland\.consumer\.)(Main|Secondary)Activity\}'
}
focus >"$out/foreground-before.txt"
transport=$(read_transport)
read -r buffer kwin_pid <<<"$transport"
[[ $buffer =~ ^(default|shm|dmabuf)$ && $kwin_pid =~ ^[1-9][0-9]*$ ]]
printf 'container=%s\nandroid_boot=%s\ncontainer_pid=%s\nwayland_buffer=%s\nkwin_pid=%s\n' \
    "$container" "$boot" "$pid" "$buffer" "$kwin_pid" >"$out/run.txt"

stage=
cleanup() {
    local status=$?
    trap - EXIT
    if [[ $stage =~ ^/run/mmga-desktop-media\.[[:alnum:]]{8}$ ]]; then
        if same_session; then
            device 10s "$cli --name=$container --user=root run -- /usr/bin/rm -r -- $stage" || status=1
        else
            status=1
        fi
    fi
    mmga_finish_gpu_guard || status=1
    printf 'Desktop media evidence in %s (exit %s)\n' "$out" "$status" >&2
    exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
stage=$(guest 10s <<'GUEST'
set -euo pipefail
test "$(stat -f -c %T /run)" = tmpfs
stage=$(mktemp -d /run/mmga-desktop-media.XXXXXXXX)
printf '%s\n' "$stage"
GUEST
)
[[ $stage =~ ^/run/mmga-desktop-media\.[[:alnum:]]{8}$ ]]
device 22s "$cli --name=$container --user=root --stdin run -- /usr/bin/tee $stage/input" <"$input" >/dev/null
sha256sum -- "$input" >"$out/input.sha256"
guest 10s "$stage" >"$out/staged.sha256" <<'GUEST'
set -eu
chmod 755 "$1"
install -d -m 700 -o MMGA -g MMGA "$1/work"
chmod 644 "$1/input"
sha256sum "$1/input"
GUEST
diff -u <(awk '{print $1}' "$out/input.sha256") <(awk '{print $1}' "$out/staged.sha256")
codec_log=/data/adb/modules/mmga_v2/components/media/run/daemon.log
if [[ $mode == mpv ]]; then
    mmga_start_gpu_guard "$serial" "$boot" "$out"
    begin=$(device 5s "stat -c %d:%i:%s $codec_log")
    [[ $begin =~ ^[0-9]+:[0-9]+:[0-9]+$ ]]
fi
result=0
guest 37s "$stage $mode $buffer $kwin_pid" >"$out/run.log" 2>&1 <<'GUEST' || result=$?
set -euo pipefail
stage=$1 mode=$2 buffer=$3 kwin_pid=$4
[[ $(readlink "/proc/$kwin_pid/exe") == /usr/bin/kwin_wayland ]]
nsenter --target "$kwin_pid" --mount -- unshare --mount --propagation private \
    /bin/bash -s -- "$stage" "$mode" "$buffer" <<'PRIVATE'
set -euo pipefail
stage=$1 mode=$2 buffer=$3
export XDG_RUNTIME_DIR=/run/mmga-droidspaces-desktop/wayland WAYLAND_DISPLAY=wayland-0
export HOME=/home/MMGA USER=MMGA LOGNAME=MMGA LC_ALL=C.UTF-8
export XDG_CACHE_HOME="$stage/work/cache"
export XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=KDE
unset DISPLAY
as_mmga=(setpriv --reuid=MMGA --regid=MMGA --init-groups --)
if [[ $mode == audio ]]; then
    "${as_mmga[@]}" pactl list short sinks
    "${as_mmga[@]}" pactl list short sources
    "${as_mmga[@]}" pactl get-sink-volume anland-speaker
    "${as_mmga[@]}" pactl get-sink-mute anland-speaker
    "${as_mmga[@]}" pactl get-source-volume anland-mic
    "${as_mmga[@]}" pactl get-source-mute anland-mic
    "${as_mmga[@]}" python3 "$stage/input" --run "$stage/work/test"
else
    install -m 000 /dev/null "$stage/hidden-video"
    for node in /dev/video*; do
        [[ -c $node ]] || continue
        mount --bind "$stage/hidden-video" "$node"
        [[ ! -c $node ]]
    done
    set -a
    source /etc/mmga/graphics.env
    set +a
    case $buffer in
        default) unset PANVK_KBASE_DRI3 ;;
        shm) export PANVK_KBASE_DRI3=0 ;;
        dmabuf) export PANVK_KBASE_DRI3=1 ;;
    esac
    export MESA_LOADER_DRIVER_OVERRIDE=zink GALLIUM_DRIVER=zink WAYLAND_DEBUG=client TERMUX_VA_SHM_ON_CONTROL=1
    timeout -k 2s 26s "${as_mmga[@]}" mmga-vaapi /run/mmga-vaapi/termux-va.sock mpv --no-config \
        --hwdec=vaapi-copy --vaapi-device=/dev/mali0 --hwdec-software-fallback=no \
        --vo=gpu --gpu-api=opengl --gpu-context=wayland --ao=null --no-audio \
        --force-window=yes --log-file="$stage/work/mpv.log" \
        --term-status-msg='MMGA position=${time-pos/full} vo_drops=${frame-drop-count} decoder_drops=${decoder-frame-drop-count}' \
        "$stage/input" >"$stage/work/mpv.stdout" 2>"$stage/work/wayland.log"
fi
PRIVATE
GUEST
printf '%s\n' "$result" >"$out/exit.txt"
same_session
focus >"$out/foreground-after.txt"
[[ $(read_transport) == "$transport" ]]
if [[ $mode == mpv ]]; then
    mmga_check_gpu_guard
    end=$(device 5s "stat -c %d:%i:%s $codec_log")
    [[ $end =~ ^[0-9]+:[0-9]+:[0-9]+$ && ${begin%:*} == "${end%:*}" && ${begin##*:} -le ${end##*:} ]]
    offset=$(( ${begin##*:} + 1 ))
    length=$(( ${end##*:} - ${begin##*:} ))
    device 8s '/system/bin/sh -s' >"$out/codec.log" <<ANDROID
set -eu
test "\$(stat -c %d:%i '$codec_log')" = '${begin%:*}'
tail -c +$offset '$codec_log' | head -c $length
test "\$(stat -c %d:%i '$codec_log')" = '${begin%:*}'
ANDROID
    [[ $(wc -c <"$out/codec.log") -eq $length ]]
    names=(mpv.log mpv.stdout wayland.log)
else
    names=(test/result.json test/mic.log test/speaker.log)
fi
for name in "${names[@]}"; do
    if ! device 10s "$cli --name=$container --user=root run -- /usr/bin/cat $stage/work/$name" >"$out/${name##*/}"; then
        (( result != 0 )) || result=1
    fi
done
(( result == 0 )) || exit "$result"
if [[ $mode == audio ]]; then
    python3 -c 'import json, sys; sys.exit(json.load(open(sys.argv[1]))["result"] != "pass")' "$out/result.json"
else
    grep -F 'Using hardware decoding (vaapi-copy).' "$out/mpv.log"
    grep -E 'GL_RENDERER=.*zink.*Mali-' "$out/mpv.log"
    grep -F 'Exiting... (End of file)' "$out/mpv.log"
    tr '\r' '\n' <"$out/mpv.stdout" >"$out/status.log"
    grep '^MMGA position=' "$out/status.log" | tail -n 1 | grep -E ' vo_drops=[0-9]+ decoder_drops=[0-9]+$'
    awk '
        /SHM memfd sent over control socket$/ { control[$3] = 1 }
        /handshake ok: decoder video\/avc .* transport=SHM$/ { session = $3; avc[session] = 1 }
        /^MediaCodec decoder:/ { mediatek[session] = $3 == "c2.mtk.avc.decoder" }
        /session end: [0-9]+ units in, 300 frames out$/ && control[$3] && avc[$3] && mediatek[$3] {
            printf "MEDIACODEC_AVC=%s 300 frames (control-socket SHM)\n", $3
            matched++
        }
        END { exit matched != 1 }
    ' "$out/codec.log"
    awk -v required="$buffer" -f "$repo/scripts/check-wayland-buffer-transport.awk" \
        "$out/wayland.log" >"$out/wayland-buffers.txt"
    awk -f "$repo/scripts/summarize-wayland-buffer-commits.awk" "$out/wayland.log" >"$out/wayland-commits.txt"
    awk -F= '$1 == "commits" && $2 >= 280 { found = 1 } END { exit !found }' "$out/wayland-commits.txt"
    mmga_check_gpu_guard
fi
