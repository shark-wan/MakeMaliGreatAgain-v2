#!/usr/bin/env bash
# Qualify the known Firefox EOS candidate with an unmodified Ubuntu desktop.
set -euo pipefail

usage() {
    printf 'Usage: %s [--serial ADB_SERIAL] CONTAINER FIREFOX_EOS_TAR_XZ AVC_300_MP4 NEW_EVIDENCE_DIR\n' "${0##*/}"
}

serial=127.0.0.1:5555
if [[ ${1:-} == --serial && $# -ge 2 ]]; then
    serial=$2
    shift 2
fi
if [[ ${1:-} == --help ]]; then usage; exit; fi
if (( $# != 4 )) || [[ ! $1 =~ ^[[:alnum:]][[:alnum:]_-]*$ || ! -f $2 || ! -s $3 || ! -f $3 ]]; then
    usage >&2
    exit 2
fi
container=$1 archive=$2 fixture=$3 out=$4
scripts=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
repo=$(cd -- "$scripts/../../.." && pwd -P)
source "$repo/scripts/opd2407-fault-boot.sh"
archive_hash=$(sha256sum <"$archive")
archive_hash=${archive_hash%% *}
if [[ $archive_hash != 94bae9a529a8290cf0f5b70d8caaec399fb57fa46c0b8340fb197eccb60c41da ]]; then
    printf 'Unrecognized Firefox ESR 153.7.0 EOS archive.\n' >&2
    exit 2
fi
fixture_hash=$(sha256sum <"$fixture")
fixture_hash=${fixture_hash%% *}

umask 077
mkdir -- "$out"
printf '%s  firefox.tar.xz\n%s  avc.mp4\n' "$archive_hash" "$fixture_hash" >"$out/inputs.sha256"
if [[ $serial == *:* ]]; then timeout 8s adb connect "$serial" >"$out/adb-connect.log"; fi
adb=(adb -s "$serial" shell -T)
remote_uid=$(timeout 8s "${adb[@]}" 'id -u')
device() {
    local limit=$1 command=$2
    if [[ ${remote_uid%$'\r'} != 0 ]]; then command="su -c '$command'"; fi
    timeout -k 2s "$limit" "${adb[@]}" "$command"
}
cli=$(device 8s '/system/bin/sh -s' <<'ANDROID'
for cli in /data/local/Droidspaces/bin/droidspaces /data/local/droidspaces/bin/droidspaces; do
    if [ -x "$cli" ]; then printf '%s\n' "$cli"; exit; fi
done
exit 1
ANDROID
)
case "$cli" in
    /data/local/Droidspaces/bin/droidspaces|/data/local/droidspaces/bin/droidspaces) ;;
    *) exit 1 ;;
esac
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
    if [[ $stage =~ ^/var/tmp/mmga-firefox\.[[:alnum:]]{8}$ ]]; then
        if same_container; then
            device 10s "$cli --name=$container --user=root run -- /usr/bin/rm -r -- $stage" \
                >"$out/cleanup.log" 2>&1 || status=1
        else
            status=1
        fi
    fi
    mmga_finish_gpu_guard || status=1
    printf 'Ubuntu Firefox evidence in %s (exit %s)\n' "$out" "$status"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

stage=$(guest 12s <<'GUEST'
set -euo pipefail
. /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 26.04 && $(dpkg --print-architecture) == arm64 ]]
[[ $(id -u MMGA) != 0 ]]
systemctl is-active --quiet mmga-droidspaces-desktop.service
test -S /run/mmga-vaapi/termux-va.sock
mktemp -d /var/tmp/mmga-firefox.XXXXXXXX
GUEST
)
[[ $stage =~ ^/var/tmp/mmga-firefox\.[[:alnum:]]{8}$ ]]
prefix="$cli --name=$container --user=root"
device 120s "$prefix --stdin run -- /usr/bin/tee $stage/firefox.tar.xz" <"$archive" >/dev/null
device 30s "$prefix --stdin run -- /usr/bin/tee $stage/avc.mp4" <"$fixture" >/dev/null
tar -cf - -C "$scripts" run-firefox-rdd.py run-browser-avc.py |
    device 15s "$prefix --stdin run -- /usr/bin/tar --no-same-owner -xf - -C $stage"
guest 50s "$stage $archive_hash $fixture_hash" >"$out/container.txt" <<'GUEST'
set -euo pipefail
cd -- "$1"
printf '%s  firefox.tar.xz\n%s  avc.mp4\n' "$2" "$3" | sha256sum -c -
tar -xJf firefox.tar.xz --no-same-owner
rm -- firefox.tar.xz
chmod 0755 .
chmod -R a+rX firefox
chmod 0644 avc.mp4 run-firefox-rdd.py run-browser-avc.py
install -d -m 0700 -o MMGA -g MMGA result
id MMGA
dpkg-query -W google-chrome-stable libva2 libavcodec62 mmga-mesa-wayland mmga-vaapi
sha256sum firefox/firefox firefox/libxul.so
GUEST

codec_log=/data/adb/modules/mmga_v2/components/media/run/daemon.log
mmga_start_gpu_guard "$serial" "$boot" "$out"
begin=$(device 5s "stat -c %d:%i:%s $codec_log")
[[ $begin =~ ^[0-9]+:[0-9]+:[0-9]+$ ]]
run_status=0
guest 75s "$stage" >"$out/guest.log" 2>&1 <<'GUEST' || run_status=$?
set -euo pipefail
desktop=$(systemctl show --property=MainPID --value mmga-droidspaces-desktop.service)
[[ $desktop =~ ^[1-9][0-9]*$ ]]
[[ $(readlink "/proc/$desktop/ns/mnt") != "$(readlink /proc/self/ns/mnt)" ]]
exec timeout -k 3s 70s nsenter --target "$desktop" --mount -- \
    unshare --mount --propagation private /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/bin \
    /bin/bash -s -- "$1" <<'PRIVATE'
set -euo pipefail
stage=$1
cd -- "$stage"
install -m 000 /dev/null hidden-video
for node in /dev/video*; do
    [[ -c $node ]] || continue
    mount --bind "$stage/hidden-video" "$node"
    [[ ! -c $node ]]
done
export HOME=/home/MMGA USER=MMGA LOGNAME=MMGA LC_ALL=C.UTF-8
export XDG_RUNTIME_DIR=/run/mmga-droidspaces-desktop/wayland WAYLAND_DISPLAY=wayland-0
export XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=KDE
set -a
source /etc/mmga/graphics.env
set +a
export GALLIUM_DRIVER=zink PANVK_KBASE_DRI3=1
export LD_LIBRARY_PATH="$stage/firefox:/opt/mmga/mesa-27/lib/aarch64-linux-gnu:/usr/lib/aarch64-linux-gnu/mmga-vaapi"
export MOZ_MMGA_RDD_SOFTWARE_EGL=1 MOZ_DRM_DEVICE=/dev/mali0
export TERMUX_VA_SHM_ON_CONTROL=1 DMD_VA_CONTIGUOUS_DMABUF=1 WAYLAND_DEBUG=client
as_mmga=(setpriv --reuid=MMGA --regid=MMGA --init-groups --)
test "$("${as_mmga[@]}" xdg-mime query default x-scheme-handler/https)" = google-chrome.desktop
exec "${as_mmga[@]}" /usr/bin/mmga-vaapi /run/mmga-vaapi/termux-va.sock \
    /usr/bin/python3 "$stage/run-firefox-rdd.py" "$stage/firefox/firefox" "$stage/result" \
    --desktop-user MMGA --fixture "$stage/avc.mp4" --performance --vaapi-queue-depth 2 --vaapi-timing
PRIVATE
GUEST
printf '%s\n' "$run_status" >"$out/guest-exit.txt"
same_container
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
guest 12s "$stage" <<'GUEST' | tar -xf - -C "$out"
set -euo pipefail
shopt -s nullglob
cd -- "$1/result"
files=(firefox*.log firefox-media.log*.moz_log)
if [[ -f results.json ]]; then files+=(results.json); fi
if (( ${#files[@]} )); then exec tar -cf - -- "${files[@]}"; fi
exec tar -cf - --files-from /dev/null
GUEST
verify_status=0
PYTHONDONTWRITEBYTECODE=1 python3 "$scripts/verify-mmga-v2-firefox.py" "$fixture" "$out" || verify_status=$?
(( run_status == 0 )) || exit "$run_status"
exit "$verify_status"
