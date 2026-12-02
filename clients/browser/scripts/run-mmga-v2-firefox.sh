#!/usr/bin/env bash
# Qualify the stock APT browser or the Firefox EOS candidate in Ubuntu.
set -euo pipefail

usage() {
    printf 'Usage: %s [--serial ADB_SERIAL] [--archive-sha256 SHA256] CONTAINER FIREFOX_EOS_TAR_XZ AVC_300_MP4 NEW_EVIDENCE_DIR\n' "${0##*/}"
    printf '       %s [--serial ADB_SERIAL] --stock-apt CONTAINER AVC_300_MP4 NEW_EVIDENCE_DIR\n' "${0##*/}"
    printf '       %s [--serial ADB_SERIAL] --stock-apt-default CONTAINER AVC_300_MP4 NEW_EVIDENCE_DIR\n' "${0##*/}"
    printf '       %s [--serial ADB_SERIAL] --stock-apt-web CONTAINER NEW_EVIDENCE_DIR\n' "${0##*/}"
}

serial=127.0.0.1:5555
if [[ ${1:-} == --serial && $# -ge 2 ]]; then
    serial=$2
    shift 2
fi
if [[ ${1:-} == --help ]]; then usage; exit; fi
mode=eos
expected_archive_hash=94bae9a529a8290cf0f5b70d8caaec399fb57fa46c0b8340fb197eccb60c41da
case ${1:-} in
    --stock-apt|--stock-apt-default|--stock-apt-web) mode=${1#--}; shift ;;
    --archive-sha256)
        [[ ${2:-} =~ ^[0-9a-f]{64}$ ]] || { usage >&2; exit 2; }
        expected_archive_hash=$2
        shift 2 ;;
esac
[[ ${1:-} =~ ^[[:alnum:]][[:alnum:]_-]*$ ]] || { usage >&2; exit 2; }
container=$1
shift
archive= fixture= fixture_hash=-
case $mode in
    eos)
        [[ $# == 3 && -f $1 ]] || { usage >&2; exit 2; }
        archive=$1 fixture=$2 out=$3 ;;
    stock-apt-web)
        [[ $# == 1 ]] || { usage >&2; exit 2; }
        out=$1 ;;
    *)
        [[ $# == 2 ]] || { usage >&2; exit 2; }
        fixture=$1 out=$2 ;;
esac
if [[ $mode != stock-apt-web ]]; then
    [[ -s $fixture && -f $fixture ]] || { usage >&2; exit 2; }
    fixture_hash=$(sha256sum <"$fixture")
    fixture_hash=${fixture_hash%% *}
fi
scripts=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
repo=$(cd -- "$scripts/../../.." && pwd -P)
source "$repo/scripts/opd2407-fault-boot.sh"
archive_hash=-
if [[ -n $archive ]]; then
    archive_hash=$(sha256sum <"$archive")
    archive_hash=${archive_hash%% *}
    if [[ $archive_hash != "$expected_archive_hash" ]]; then
        printf 'Firefox ESR EOS archive SHA-256 does not match the expected build.\n' >&2
        exit 2
    fi
fi
umask 077
mkdir -- "$out"
if [[ -n $fixture ]]; then printf '%s  avc.mp4\n' "$fixture_hash" >"$out/inputs.sha256"; fi
if [[ -n $archive ]]; then printf '%s  firefox.tar.xz\n' "$archive_hash" >>"$out/inputs.sha256"; fi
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

stage=$(guest 12s "$mode" <<'GUEST'
set -euo pipefail
. /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 26.04 && $(dpkg --print-architecture) == arm64 ]]
[[ $(id -u MMGA) != 0 ]]
systemctl is-active --quiet mmga-droidspaces-desktop.service
if [[ $1 != stock-apt-web ]]; then test -S /run/mmga-vaapi/termux-va.sock; fi
mktemp -d /var/tmp/mmga-firefox.XXXXXXXX
GUEST
)
[[ $stage =~ ^/var/tmp/mmga-firefox\.[[:alnum:]]{8}$ ]]
prefix="$cli --name=$container --user=root"
if [[ -n $archive ]]; then
    device 120s "$prefix --stdin run -- /usr/bin/tee $stage/firefox.tar.xz" <"$archive" >/dev/null
fi
if [[ -n $fixture ]]; then
    device 30s "$prefix --stdin run -- /usr/bin/tee $stage/avc.mp4" <"$fixture" >/dev/null
fi
tar -cf - -C "$scripts" run-firefox-rdd.py run-browser-avc.py verify-firefox-wayland-https.py |
    device 15s "$prefix --stdin run -- /usr/bin/tar --no-same-owner -xf - -C $stage"
guest 50s "$stage $archive_hash $fixture_hash" >"$out/container.txt" <<'GUEST'
set -euo pipefail
cd -- "$1"
chmod 0755 .
if [[ $3 != - ]]; then
    printf '%s  avc.mp4\n' "$3" | sha256sum -c -
    chmod 0644 avc.mp4
fi
if [[ $2 == - ]]; then
    test "$(dpkg-query -W -f='${db:Status-Status}/${Architecture}' firefox)" = installed/arm64
    dpkg-query -W firefox firefox-l10n-zh-cn
    sha256sum /usr/bin/firefox /usr/lib/firefox/libxul.so
else
    printf '%s  firefox.tar.xz\n' "$2" | sha256sum -c -
    tar -xJf firefox.tar.xz --no-same-owner
    rm -- firefox.tar.xz
    chmod -R a+rX firefox
    sha256sum firefox/firefox firefox/libxul.so
fi
chmod 0644 run-firefox-rdd.py run-browser-avc.py verify-firefox-wayland-https.py
install -d -m 0700 -o MMGA -g MMGA result
id MMGA
if [[ $3 != - ]]; then dpkg-query -W libva2 libavcodec62 mmga-mesa-wayland mmga-vaapi; fi
GUEST

codec_log=/data/adb/modules/mmga_v2/components/media/run/daemon.log
mmga_start_gpu_guard "$serial" "$boot" "$out"
if [[ $mode != stock-apt-web ]]; then
    begin=$(device 5s "stat -c %d:%i:%s $codec_log")
    [[ $begin =~ ^[0-9]+:[0-9]+:[0-9]+$ ]]
fi
run_status=0
if [[ $mode == stock-apt-web ]]; then run_timeout=110; else run_timeout=70; fi
guest "$((run_timeout + 5))s" "$stage $mode $run_timeout" >"$out/guest.log" 2>&1 <<'GUEST' || run_status=$?
set -euo pipefail
desktop=$(systemctl show --property=MainPID --value mmga-droidspaces-desktop.service)
[[ $desktop =~ ^[1-9][0-9]*$ ]]
[[ $(readlink "/proc/$desktop/ns/mnt") != "$(readlink /proc/self/ns/mnt)" ]]
exec timeout -k 3s "${3}s" nsenter --target "$desktop" --mount -- \
    unshare --mount --propagation private /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/bin \
    /bin/bash -s -- "$1" "$2" <<'PRIVATE'
set -euo pipefail
stage=$1
mode=$2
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
export GALLIUM_DRIVER=zink MESA_LOADER_DRIVER_OVERRIDE=zink WAYLAND_DEBUG=client
as_mmga=(setpriv --reuid=MMGA --regid=MMGA --init-groups --)
browser=/usr/bin/firefox
if [[ $mode == stock-apt-web ]]; then
    unset LC_ALL
    export LANG=zh_CN.UTF-8 LANGUAGE=zh_CN:en_US
    probe=("${as_mmga[@]}" /usr/bin/python3 "$stage/verify-firefox-wayland-https.py" "$browser")
    status=0
    timeout -k 3s 48s "${probe[@]}" 'https://www.baidu.com/s?wd=Linux' "$stage/result/baidu.json" \
        --desktop-user MMGA --results-selector '#content_left .result h3' --expected-text Linux || status=1
    timeout -k 3s 48s "${probe[@]}" 'https://cn.bing.com/search?q=Linux' "$stage/result/bing.json" \
        --desktop-user MMGA --results-selector '#b_results .b_algo h2' --expected-text Linux || status=1
    exit "$status"
fi
options=(--stock-apt)
vaapi=()
if [[ $mode == stock-apt-default ]]; then
    options+=(--default-video-settings)
else
    export PANVK_KBASE_DRI3=1
    export LD_LIBRARY_PATH="/opt/mmga/mesa-27/lib/aarch64-linux-gnu:/usr/lib/aarch64-linux-gnu/mmga-vaapi"
    export MOZ_DRM_DEVICE=/dev/mali0 TERMUX_VA_SHM_ON_CONTROL=1 DMD_VA_CONTIGUOUS_DMABUF=1
    vaapi=(/usr/bin/mmga-vaapi /run/mmga-vaapi/termux-va.sock)
fi
if [[ $mode == eos ]]; then
    browser=$stage/firefox/firefox
    export LD_LIBRARY_PATH="$stage/firefox:$LD_LIBRARY_PATH" MOZ_MMGA_RDD_SOFTWARE_EGL=1
    options=(--vaapi-queue-depth 2 --vaapi-timing)
fi
exec "${as_mmga[@]}" "${vaapi[@]}" \
    /usr/bin/python3 "$stage/run-firefox-rdd.py" "$browser" "$stage/result" \
    --desktop-user MMGA --fixture "$stage/avc.mp4" --performance "${options[@]}"
PRIVATE
GUEST
printf '%s\n' "$run_status" >"$out/guest-exit.txt"
same_container
mmga_check_gpu_guard
if [[ $mode == stock-apt-web ]]; then
    guest 12s "$stage" <<'GUEST' | tar -xf - -C "$out"
set -euo pipefail
shopt -s nullglob
cd -- "$1/result"
files=(*.json)
if (( ${#files[@]} )); then exec tar -cf - -- "${files[@]}"; fi
exec tar -cf - --files-from /dev/null
GUEST
    if (( run_status == 0 )); then [[ -s $out/baidu.json && -s $out/bing.json ]]; fi
    exit "$run_status"
fi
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
verify_options=()
if [[ $mode != eos ]]; then verify_options=(--stock-apt); fi
if [[ $mode == stock-apt-default ]]; then verify_options+=(--playback-only); fi
PYTHONDONTWRITEBYTECODE=1 python3 "$scripts/verify-mmga-v2-firefox.py" \
    "${verify_options[@]}" "$fixture" "$out" || verify_status=$?
(( run_status == 0 )) || exit "$run_status"
exit "$verify_status"
