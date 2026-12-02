#!/usr/bin/env bash
set -euo pipefail

usage() {
    printf 'Usage: %s [--serial HOST:PORT_OR_USB_SERIAL] [--render-node-override DRM_NODE]\n' "${0##*/}"
    printf '       [--gpu-sandbox-start-early] [--chromium-candidate] CONTAINER AVC_300_MP4 NEW_EVIDENCE_DIR\n'
    printf 'The DRM override and early GPU sandbox options apply to the explicit Mali round.\n'
    printf 'The candidate option runs both rounds with /opt/mmga/chromium-candidate/chrome.\n'
}

serial=127.0.0.1:5555
render_node=-
early_sandbox=0
browser=google-chrome
while [[ ${1:-} == --* ]]; do
    case $1 in
        --serial)
            [[ -n ${2:-} && $2 != --* ]] || { usage >&2; exit 2; }
            serial=$2
            shift 2
            ;;
        --render-node-override)
            render_node=${2:-}
            if [[ ! $render_node =~ ^(/run/mmga-droidspaces-desktop/drm/card[0-9]+|/dev/dri/(card|renderD)[0-9]+)$ ]]; then
                usage >&2
                exit 2
            fi
            shift 2
            ;;
        --gpu-sandbox-start-early) early_sandbox=1; shift ;;
        --chromium-candidate) browser=chromium-candidate; shift ;;
        --help) usage; exit ;;
        *) usage >&2; exit 2 ;;
    esac
done
if (( $# != 3 )) || [[ ! $1 =~ ^[[:alnum:]][[:alnum:]_-]*$ || ! -s $2 || ! -f $2 ]]; then
    usage >&2
    exit 2
fi
container=$1 fixture=$2 out=$3
scripts=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
repo=$(cd -- "$scripts/../../.." && pwd -P)
source "$repo/scripts/opd2407-fault-boot.sh"
umask 077
mkdir -- "$out"
printf 'mali_gpu_sandbox_start_early=%s\nmali_render_node_override=%s\nbrowser=%s\n' \
    "$early_sandbox" "$render_node" "$browser" >"$out/run-options.txt"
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
    # Commands contain only trusted literals and validated arguments.
    if [[ ${remote_uid%$'\r'} != 0 ]]; then command="su -c '$command'"; fi
    timeout -k 2s "$limit" "${adb[@]}" "$command"
}
android() { device "$1" '/system/bin/sh -s'; }
guest() { device "$1" "$cli --name=$container --user=root --stdin run -- /bin/bash -s -- ${2:-}"; }
boot=$(device 5s 'cat /proc/sys/kernel/random/boot_id')
mmga_require_gpu_boot "$boot"
target=$(device 5s "$cli --name=$container pid")
[[ $target =~ ^[1-9][0-9]*$ && $target != 1 ]]
pid_namespace=$(device 5s "stat -Lc %i /proc/$target/ns/pid")
[[ $pid_namespace =~ ^[0-9]+$ ]]
same_container() {
    [[ $(device 5s 'cat /proc/sys/kernel/random/boot_id') == "$boot" &&
       $(device 5s "$cli --name=$container pid") == "$target" &&
       $(device 5s "stat -Lc %i /proc/$target/ns/pid") == "$pid_namespace" ]]
}

stage=
cleanup() {
    local status=$?
    trap - EXIT
    trap '' HUP INT TERM
    if [[ $stage =~ ^/run/mmga-chrome\.[[:alnum:]]{8}$ ]]; then
        if same_container && guest 10s "$stage" >>"$out/cleanup.log" 2>&1 <<'GUEST'
set -euo pipefail
rm -r -- "$1"
GUEST
        then
            printf 'Guest stage removed.\n' >>"$out/cleanup.log"
        else
            status=1
        fi
    fi
    mmga_finish_gpu_guard || status=1
    printf 'Chrome qualification evidence in %s (exit %s)\n' "$out" "$status"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

stage=$(guest 12s "$browser" <<'GUEST'
set -euo pipefail
. /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 26.04 && $(dpkg --print-architecture) == arm64 ]]
[[ $(id -u MMGA) != 0 ]]
systemctl is-active --quiet mmga-droidspaces-desktop.service
dpkg-query -W -f='${db:Status-Status}/${Architecture}\n' google-chrome-stable | grep -Fxq installed/arm64
if [[ $1 == chromium-candidate ]]; then
    test -x /opt/mmga/chromium-candidate/chrome
fi
test -S /run/mmga-vaapi/termux-va.sock
mktemp -d /run/mmga-chrome.XXXXXXXX
GUEST
)
[[ $stage =~ ^/run/mmga-chrome\.[[:alnum:]]{8}$ ]]
copy_input() {
    device 22s "$cli --name=$container --user=root --stdin run -- /usr/bin/tee $stage/$2" \
        <"$1" >/dev/null
}
probe=$scripts/verify-chromium-wayland-https.py
copy_input "$fixture" fixture.mp4
copy_input "$probe" probe.py
sha256sum -- "$fixture" "$probe" >"$out/inputs.sha256"
guest 10s "$stage $browser" >"$out/container.txt" <<'GUEST'
set -euo pipefail
chmod 0755 "$1"
chmod 0644 "$1/fixture.mp4" "$1/probe.py"
install -d -m 0700 -o MMGA -g MMGA "$1/default" "$1/mali"
sha256sum "$1/fixture.mp4" "$1/probe.py"
dpkg-query -W google-chrome-stable mmga-mesa-wayland mmga-vaapi
id MMGA
if [[ $2 == chromium-candidate ]]; then
    candidate=/opt/mmga/chromium-candidate
    sha256sum "$candidate/chrome"
    if [[ -f $candidate/chrome-sandbox ]]; then
        stat -Lc '%n uid=%u mode=%a' "$candidate/chrome-sandbox"
        sha256sum "$candidate/chrome-sandbox"
    fi
fi
GUEST
diff -u <(awk '{print $1}' "$out/inputs.sha256") <(head -n 2 "$out/container.txt" | awk '{print $1}')

run_chrome() {
    guest 54s "$stage $1 $render_node $early_sandbox $browser" >"$out/$1.log" 2>&1 <<'GUEST'
set -euo pipefail
stage=$1 round=$2 render_node=$3 early_sandbox=$4 browser=$5
desktop=$(systemctl show --property=MainPID --value mmga-droidspaces-desktop.service)
[[ $desktop =~ ^[1-9][0-9]*$ ]]
desktop_ns=$(readlink "/proc/$desktop/ns/mnt")
[[ $desktop_ns != "$(readlink /proc/self/ns/mnt)" ]]
exec timeout -k 2s 47s nsenter --target "$desktop" --mount -- \
    unshare --mount --propagation private /bin/bash -s -- \
    "$stage" "$round" "$render_node" "$early_sandbox" "$browser" <<'PRIVATE'
set -euo pipefail
stage=$1 round=$2 render_node=$3 early_sandbox=$4 browser=$5
view=$stage/$round
install -m 000 /dev/null "$stage/hidden-video"
for node in /dev/video*; do
    [[ -c $node ]] || continue
    mount --bind "$stage/hidden-video" "$node"
    [[ ! -c $node ]]
done
export HOME=/home/MMGA USER=MMGA LOGNAME=MMGA XDG_CURRENT_DESKTOP=KDE
export XDG_RUNTIME_DIR=/run/mmga-droidspaces-desktop/wayland WAYLAND_DISPLAY=wayland-0
export XDG_SESSION_TYPE=wayland LC_ALL=C.UTF-8
unset DISPLAY
set -a
source /etc/mmga/graphics.env
set +a
export GALLIUM_DRIVER=zink
as_mmga=(setpriv --reuid=MMGA --regid=MMGA --init-groups --)
test "$("${as_mmga[@]}" xdg-mime query default x-scheme-handler/https)" = google-chrome.desktop
args=(/usr/bin/python3 "$stage/probe.py" --qualify-chrome --avc-fixture "$stage/fixture.mp4"
      --expect-frames 300 "$view/result.json")
executable=/opt/google/chrome/chrome
if [[ $browser == chromium-candidate ]]; then
    executable=/opt/mmga/chromium-candidate/chrome
    args+=(--binary "$executable")
fi
if [[ $round == mali ]]; then
    export TERMUX_VA_SHM_ON_CONTROL=1 DMD_VA_CONTIGUOUS_DMABUF=1
    args=(/usr/bin/mmga-vaapi /run/mmga-vaapi/termux-va.sock "${args[@]}" --mali-vaapi)
    if [[ $early_sandbox == 1 ]]; then
        args+=(--gpu-sandbox-start-early)
    fi
    if [[ $render_node != - ]]; then
        "${as_mmga[@]}" /usr/bin/python3 - "$render_node" <<'PY'
import ctypes as C
import os
import stat
import sys

with open(sys.argv[1], "r+b", buffering=0) as device:
    info = os.fstat(device.fileno())
    if not stat.S_ISCHR(info.st_mode) or os.major(info.st_rdev) != 226:
        sys.exit("Expected a DRM device.")
    drm = C.CDLL("libdrm.so.2")
    drm.drmGetVersion.argtypes = [C.c_int]
    drm.drmGetVersion.restype = C.c_void_p
    drm.drmFreeVersion.argtypes = [C.c_void_p]
    version = drm.drmGetVersion(device.fileno())
    if not version:
        sys.exit("drmGetVersion failed on the graphics override.")
    drm.drmFreeVersion(version)
    gbm = C.CDLL("libgbm.so.1")
    gbm.gbm_create_device.argtypes = [C.c_int]
    gbm.gbm_create_device.restype = C.c_void_p
    gbm.gbm_device_get_backend_name.argtypes = [C.c_void_p]
    gbm.gbm_device_get_backend_name.restype = C.c_char_p
    gbm.gbm_device_destroy.argtypes = [C.c_void_p]
    backend = gbm.gbm_create_device(device.fileno())
    if not backend:
        sys.exit("gbm_create_device failed on the graphics override.")
    name = gbm.gbm_device_get_backend_name(backend).decode()
    print(f"DRM graphics override {sys.argv[1]} 226:{os.minor(info.st_rdev)} GBM={name}")
    gbm.gbm_device_destroy(backend)
PY
        args+=(--render-node-override "$render_node")
    fi
fi
"${as_mmga[@]}" "${args[@]}" &
probe=$!
(
    uid=$(id -u MMGA)
    while kill -0 "$probe" 2>/dev/null; do
        while read -r pid; do
            flags=$(awk '$1 == "Seccomp:" {mode=$2} $1 == "Seccomp_filters:" {filters=$2}
                END {if (mode != "" && filters != "") print mode "\t" filters}' "/proc/$pid/status") || continue
            maps=$(awk '/\/libvulkan_panfrost\.so$/ {vk=1}
                /\/mmga-vaapi\/dri\/(libgallium|termuxva)_drv_video\.so$/ {va=1}
                END {printf "%d\t%d", vk, va}' "/proc/$pid/maps") || continue
            printf '%s\t%s\t%s\n' "$pid" "$flags" "$maps"
        done < <(ps -ao pid,ppid,uid,args --no-headers -e | awk -v owner="$uid" -v root="$probe" \
            -v executable="$executable" '
            { parent[$1]=$2 }
            $3 == owner && $4 == executable && $0 ~ / --type=gpu-process( |$)/ { gpu[$1]=1 }
            END {
                for (id in gpu) {
                    for (pid=id; pid>1 && pid in parent; pid=parent[pid]) {
                        if (parent[pid] == root) { print id; break }
                    }
                }
            }')
        sleep .25
    done
) >"$stage/$round-gpu.tsv" 2>"$stage/$round-gpu-errors.log" &
sampler=$!
status=0
wait "$probe" || status=$?
wait "$sampler"
exit "$status"
PRIVATE
GUEST
}

read_result() {
    local round=$1 name=$2
    device 8s "cat /proc/$target/root$stage/$round/$name" >"$out/$round-$name"
}

codec_log=/data/adb/modules/mmga_v2/components/media/run/daemon.log
codec_offset() { device 5s "stat -c %d:%i:%s $codec_log"; }
mmga_start_gpu_guard "$serial" "$boot" "$out"
for round in default mali; do
    same_container
    codec_begin=$(codec_offset)
    [[ $codec_begin =~ ^[0-9]+:[0-9]+:[0-9]+$ ]]
    round_status=0
    run_chrome "$round" || round_status=$?
    printf '%s\n' "$round_status" >"$out/$round-exit.txt"
    same_container
    mmga_check_gpu_guard
    for name in result.json result.wayland.log; do read_result "$round" "$name" || :; done
    for name in gpu.tsv gpu-errors.log; do
        device 8s "cat /proc/$target/root$stage/$round-$name" >"$out/$round-$name" || :
    done
    codec_end=$(codec_offset)
    if [[ $codec_end =~ ^[0-9]+:[0-9]+:[0-9]+$ && ${codec_begin%:*} == "${codec_end%:*}" &&
          ${codec_begin##*:} -le ${codec_end##*:} ]]; then
        offset=$(( ${codec_begin##*:} + 1 ))
        length=$(( ${codec_end##*:} - ${codec_begin##*:} ))
        device 8s "/system/bin/sh -s" >"$out/$round-codec.log" <<ANDROID
set -eu
test "\$(stat -c %d:%i '$codec_log')" = '${codec_begin%:*}'
tail -c +$offset '$codec_log' | head -c $length
test "\$(stat -c %d:%i '$codec_log')" = '${codec_begin%:*}'
ANDROID
    fi
done
python3 "$scripts/verify-mmga-v2-chrome.py" "$out"
