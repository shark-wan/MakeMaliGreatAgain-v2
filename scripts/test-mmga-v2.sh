#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat <<'HELP'
Usage: test-mmga-v2.sh [--serial HOST:PORT_OR_USB_SERIAL] [--mesa-deb MESA_DEB] [--developer-runtime] CONTAINER NEW_EVIDENCE_DIR
       test-mmga-v2.sh [--serial HOST:PORT_OR_USB_SERIAL] [--mesa-deb MESA_DEB] --manual-start CONTAINER NEW_EVIDENCE_DIR
       test-mmga-v2.sh [--serial HOST:PORT_OR_USB_SERIAL] [--mesa-deb MESA_DEB] --host-only NEW_EVIDENCE_DIR
HELP
}

serial=127.0.0.1:5555
mode=release
expected_run_at_boot=1
mesa_deb=
while (( $# )); do
    case $1 in
        --serial) (( $# >= 2 )) || { usage >&2; exit 2; }; serial=$2; shift 2;;
        --mesa-deb) (( $# >= 2 )) || { usage >&2; exit 2; }; mesa_deb=$2; shift 2;;
        --developer-runtime) mode=developer-runtime; shift;;
        --manual-start) expected_run_at_boot=0; shift;;
        --host-only) mode=host-only; shift;;
        --help) usage; exit;;
        --*) usage >&2; exit 2;;
        *) break;;
    esac
done
if [[ $expected_run_at_boot == 0 && $mode != release ]]; then
    printf '%s\n' '--manual-start requires release runtime validation.' >&2
    exit 2
fi
if [[ $mode == host-only ]]; then
    (( $# == 1 )) || { usage >&2; exit 2; }
else
    if (( $# != 2 )) || [[ ! $1 =~ ^[[:alnum:]][[:alnum:]_-]*$ ]]; then
        usage >&2
        exit 2
    fi
    container=$1
fi
out=${!#}
umask 077
mkdir -- "$out"
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
android_share_marker=
guest_share_marker=
finish() {
    local result=$?
    trap - EXIT
    if [[ -n $android_share_marker ]]; then
        if ! timeout -k 2s 10s "${adb[@]}" "$root_sh" >>"$out/storage.txt" 2>&1 <<ANDROID
rm -f -- '$android_share_marker' '$guest_share_marker'
ANDROID
        then
            printf 'Could not remove the Android storage test markers.\n' >&2
            result=1
        fi
    fi
    printf 'Evidence directory: %s\n' "$out" >&2
    exit "$result"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

probe_args=("$serial")
if [[ -n $mesa_deb ]]; then probe_args+=("$mesa_deb"); fi
timeout -k 3s 35s "$repo/scripts/mmga-v2-probe.sh" "${probe_args[@]}" >"$out/android.tsv"
[[ $mode != host-only ]] || { cat "$out/android.tsv"; exit 0; }

expected_version=unspecified
expected_icd=unspecified
if [[ -n $mesa_deb ]]; then
    expected_version=$(awk -F '\t' '$1 == "driver_candidate_version" { print $2 }' "$out/android.tsv")
    expected_icd=$(awk -F '\t' '$1 == "driver_candidate_icd_sha256" { print $2 }' "$out/android.tsv")
    if [[ ! $expected_version =~ ^27\.[0-9]+\.[0-9]+~devel\+git[0-9a-f]{12}-[0-9]+$ ||
          ! $expected_icd =~ ^[0-9a-f]{64}$ ]]; then
        printf 'The supplied Mesa package did not match the Android Kbase report.\n' >&2
        exit 1
    fi
fi

awk -F '\t' '$1 == "selinux" && $2 == "Enforcing" { enforcing=1 }
             $1 == "mali_char_device_count" && $2 == 1 { gpu=1 }
             $1 == "anland_package" && $2 == "installed" { anland=1 }
             END {exit !(enforcing && gpu && anland)}' "$out/android.tsv" || {
    printf '%s\n' 'The device needs SELinux Enforcing, a Mali device and Anland.' >&2
    exit 1
}
cli=$(awk -F '\t' '$1 == "droidspaces_binary" {print $2}' "$out/android.tsv")
case "$cli" in
    /data/local/Droidspaces/bin/droidspaces|/data/local/droidspaces/bin/droidspaces) ;;
    *) printf '%s\n' 'Droidspaces CLI unavailable.' >&2; exit 1;;
esac
adb=(adb -s "$serial" shell -T)
remote_uid=$(timeout 10s "${adb[@]}" 'id -u')
root_sh='/system/bin/sh -s'
if [[ ${remote_uid%$'\r'} != 0 ]]; then root_sh="su -c '$root_sh'"; fi

if [[ $mode == release ]]; then
    timeout -k 2s 20s "${adb[@]}" "$root_sh" >"$out/kernelsu.txt" 2>&1 <<'ANDROID'
set -eu
set -x
modules=/data/adb/modules
module=$modules/mmga_v2
report=$module/components/capabilities/capabilities.tsv
grep -qxF id=mmga_v2 "$module/module.prop"
test ! -e "$module/disable"
test ! -e "$module/remove"
for previous in mmga_opd2407_panel mmga_opd2407_vaapi mmga_capabilities \
    mmga_kbase_opd2407 mmga_anland_consumer mmga_media; do
    test ! -e "$modules/$previous"
done
test "$(stat -c '%u:%g:%a' "$report")" = 0:0:600
grep -xF "$(printf 'driver_selection\tguest-validation-required')" "$report"
grep -xF 'Y' /sys/module/mmga_mali_pidns/parameters/active
grep -F 'Anland ready' "$module/components/anland/run/service.log" | tail -n 1
ANDROID
fi

timeout -k 2s 20s "${adb[@]}" "$root_sh" >"$out/droidspaces.txt" 2>&1 <<ANDROID
set -eu
pid=\$("$cli" --name='$container' pid)
case "\$pid" in ''|0*|1|*[!0-9]*) exit 1;; esac
"$cli" --name='$container' info
printf 'Android network namespace: '
readlink /proc/1/ns/net
if [ "\$(readlink /proc/1/ns/net)" = "\$(readlink /proc/\$pid/ns/net)" ]; then
    printf '%s\n' 'Guest joins Android network namespace.'
else
    printf '%s\n' 'Guest uses a different network namespace.' >&2
    exit 1
fi
ANDROID

run_guest() {
    local user=$1 seconds=$2 log=$3 command
    # CLI path, container name, user and mode have been restricted to shell-safe values.
    command="$cli --name=$container --user=$user --stdin run -- /bin/bash -s -- $mode $expected_version $expected_icd"
    if [[ $# == 4 ]]; then command+=" $4"; fi
    if [[ ${remote_uid%$'\r'} != 0 ]]; then
        command="su -c '$command'"
    fi
    if ! timeout -k 3s "$seconds" "${adb[@]}" "$command" >"$out/$log" 2>&1; then
        tail -n 40 -- "$out/$log" >&2
        return 1
    fi
}

if [[ $mode == release ]]; then
    if ! timeout -k 2s 42s "${adb[@]}" "$root_sh" >"$out/anland-readiness.txt" 2>&1 <<'ANDROID'
set -eu
attempts=12
while [ "$attempts" -gt 0 ]; do
    focus=$(timeout 2 dumpsys window | grep mCurrentFocus || :)
    if printf '%s\n' "$focus" | grep -Eq 'com\.anland\.consumer(\.mali)?/(\.|com\.anland\.consumer\.)(Main|Secondary)Activity\}'; then
        printf 'ANLAND_FOREGROUND=ready\n%s\n' "$focus"
        exit 0
    fi
    attempts=$((attempts - 1))
    if [ "$attempts" -gt 0 ]; then sleep 1; fi
done
printf 'ANLAND_FOREGROUND=timeout\n%s\n' "$focus"
exit 1
ANDROID
    then
        cat "$out/anland-readiness.txt" >&2
        printf 'Anland foreground was not verified. Check the Android window status for the %s Anland session before rerunning.\n' "$container" >&2
        exit 1
    fi
fi

run_guest root 35s container.txt "$expected_run_at_boot" <<'GUEST'
set -euo pipefail
export LC_ALL=C
set -x
. /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 26.04 && $(dpkg --print-architecture) == arm64 ]]
df --block-size=1 --output=source,fstype,size,used,avail,pcent,target /
config=/run/droidspaces/container.config
for setting in net_mode=host disable_ipv6=0 dns_servers=8.8.8.8 enable_android_storage=1 \
        enable_hw_access=1 enable_anland=1 privileged=full "run_at_boot=$4"; do
    [[ $(awk -F= -v key="${setting%%=*}" '$1 == key' "$config") == "$setting" ]]
done
coldplug=$(systemctl show systemd-udev-trigger.service --no-pager \
    -p DropInPaths -p ConditionResult -p ConditionTimestampMonotonic -p ExecMainStartTimestampMonotonic)
printf '%s\n' "$coldplug"
if ! grep -Eq '^DropInPaths=(.* )?/etc/systemd/system/systemd-udev-trigger\.service\.d/10-droidspaces\.conf( .*|$)' <<<"$coldplug" ||
   ! grep -Fxq 'ConditionResult=no' <<<"$coldplug" ||
   ! grep -Eq '^ConditionTimestampMonotonic=[1-9][0-9]*$' <<<"$coldplug" ||
   ! grep -Fxq 'ExecMainStartTimestampMonotonic=0' <<<"$coldplug"; then
    printf '%s\n' 'The Droidspaces guest did not skip systemd udev coldplug at startup.' >&2
    exit 1
fi
grep -Ex 'nameserver[[:blank:]]+8\.8\.8\.8' /etc/resolv.conf
test "$(cat /proc/sys/net/ipv6/conf/all/disable_ipv6)" = 0
mountpoint -q /storage/emulated/0
awk -F= '$1 == "bind_mounts" {print $2}' "$config" | tr ',' '\n' |
    grep -Fx /data/media/0/Download/MMGA:/mnt/mmga-share
mountpoint -q /mnt/mmga-share
grep -E '^Components:.*\buniverse\b' /etc/apt/sources.list.d/ubuntu.sources
id -Gn MMGA | tr ' ' '\n' | grep -Fx sudo
sudo -l -U MMGA
test "$(getent passwd MMGA | cut -d: -f6)" = /home/MMGA
for package in kde-plasma-desktop kwin-wayland mmga-mesa-wayland mmga-clvk mmga-vaapi mmga-v2-runtime-checks \
    konsole fonts-noto-cjk fcitx5-chinese-addons firefox-l10n-zh-cn; do
    status=$(dpkg-query -W -f='${db:Status-Status}\t${Version}\n' "$package")
    [[ $status == installed$'\t'* ]]
done
test "$(dpkg-query -W -f='${db:Status-Status}/${Architecture}' firefox)" = installed/arm64
test -x /usr/lib/firefox/firefox
test "$(readlink -f /etc/alternatives/x-www-browser)" = "$(readlink -f /usr/bin/firefox)"
test "$(LC_ALL=zh_CN.UTF-8 locale charmap)" = UTF-8
locale -a | awk '/^en_US\.utf8$/ { en=1 } /^zh_CN\.utf8$/ { zh=1 } END { exit !(en && zh) }'
grep -Fx LANG=zh_CN.UTF-8 /etc/locale.conf
test "$(getent passwd MMGA | cut -d: -f7)" = /bin/bash
test "$(runuser -u MMGA -- kreadconfig6 --file kwalletrc --group Wallet --key Enabled --default true)" = false
mesa_version=$(dpkg-query -W -f='${Version}' mmga-mesa-wayland)
[[ $mesa_version =~ ^27\. && ( $2 == unspecified || $mesa_version == "$2" ) ]]
dpkg-query -W -f='${Package}\t${db:Status-Status}\n' | awk -F '\t' '
    $2 == "installed" && $1 ~ /^(google-chrome($|-)|kubuntu-desktop$|snapd($|-)|snap-confine|ubuntu-core-launcher|plasma-discover-backend-snap|fwupd-snap|gnome-shell($|-)|gnome-session($|-)|gnome-control-center($|-)|gnome-initial-setup|gdm3|ubuntu-session|vanilla-gnome-desktop|ubuntu-desktop($|-)|gnome-software($|-)|xdg-desktop-portal-gnome$)/ { print; unexpected=1 }
    END { exit unexpected }'
if [[ $1 == developer-runtime ]]; then
    test -S /run/display.sock
    systemctl is-active mmga-droidspaces-desktop.service
else
    for profile in AC Battery LowBattery; do
        idle_off=$(runuser -u MMGA -- kreadconfig6 --file powerdevilrc --group "$profile" \
            --group Display --key TurnOffDisplayWhenIdle --default true)
        if [[ $idle_off != false ]]; then
            printf 'PowerDevil %s would turn off the Anland desktop when idle.\n' "$profile" >&2
            exit 1
        fi
    done
fi
GUEST

{
    cat <<'GUEST'
set -euo pipefail
export LC_ALL=C
read_transport() {
    bash -s <<'READ_TRANSPORT'
GUEST
    cat "$repo/scripts/read-mmga-v2-desktop-transport.sh"
    cat <<'GUEST'
READ_TRANSPORT
}
deadline=$((SECONDS + 30))
while :; do
    if [[ -S /run/display.sock && -S /run/mmga-droidspaces-desktop/wayland/wayland-0 ]] &&
       transport=$(read_transport 2>&1) && [[ $transport =~ ^(default|shm|dmabuf)\ ([1-9][0-9]*)$ ]]; then
        printf 'WAYLAND_TRANSPORT=%s\nKWIN_PID=%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
        exit 0
    fi
    if [[ $1 == developer-runtime ]]; then
        printf 'WAYLAND_TRANSPORT=unavailable\n'
        exit 0
    fi
    if (( SECONDS >= deadline )); then
        printf 'WAYLAND_TRANSPORT=timeout. Anland was foreground, but the running KWin session and its Wayland socket did not become ready.\n' >&2
        if [[ -n ${transport:-} ]]; then printf '%s\n' "$transport" >&2; fi
        timeout 4s systemctl --no-pager --lines=15 status mmga-droidspaces-desktop.service >&2 || :
        exit 1
    fi
    sleep 2
done
GUEST
} | run_guest root 42s wayland-readiness.txt
transport=$(sed -n 's/^WAYLAND_TRANSPORT=//p' "$out/wayland-readiness.txt")
[[ $transport =~ ^(default|shm|dmabuf|unavailable)$ ]]

run_guest MMGA 40s network.txt <<'GUEST'
set -euo pipefail
export LC_ALL=C
timeout 8s getent ahosts ports.ubuntu.com
curl --fail --silent --show-error --connect-timeout 6 --max-time 10 \
    --retry 1 --retry-max-time 24 \
    --output /dev/null --write-out 'Ubuntu APT HTTPS status: %{http_code}\n' \
    https://ports.ubuntu.com/ubuntu-ports/dists/resolute/InRelease
GUEST

nonce=$(</proc/sys/kernel/random/uuid)
[[ $nonce =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]]
share=/storage/emulated/0/Download/MMGA
android_name=mmga-v2-smoke-$nonce-android
guest_name=mmga-v2-smoke-$nonce-guest
android_share_marker=$share/$android_name
guest_share_marker=$share/$guest_name
timeout -k 2s 15s "${adb[@]}" "$root_sh" >"$out/storage.txt" 2>&1 <<ANDROID
set -euC
umask 022
test ! -e '$guest_share_marker'
test ! -L '$guest_share_marker'
printf '%s\n' '$nonce' >'$android_share_marker'
printf '%s\n' 'Android storage marker created.'
ANDROID
run_guest MMGA 20s storage-guest.txt "$nonce" <<'GUEST'
set -euo pipefail
set -C
umask 022
test "$(id -un)" = MMGA
share=/mnt/mmga-share
mountpoint -q "$share"
test "$(cat "$share/mmga-v2-smoke-$4-android")" = "$4"
printf '%s\n' "$4" >"$share/mmga-v2-smoke-$4-guest"
printf '%s\n' 'MMGA read the Android marker and wrote a guest marker.'
GUEST
timeout -k 2s 15s "${adb[@]}" "$root_sh" >>"$out/storage.txt" 2>&1 <<ANDROID
set -eu
test "\$(cat '$guest_share_marker')" = '$nonce'
printf '%s\n' 'Android read the MMGA marker.'
ANDROID

if [[ $transport != unavailable ]]; then
    run_guest root 12s wayland-before-graphics.txt <"$repo/scripts/read-mmga-v2-desktop-transport.sh"
    kwin_pid=$(sed -n 's/^KWIN_PID=//p' "$out/wayland-readiness.txt")
    if [[ $(<"$out/wayland-before-graphics.txt") != "$transport $kwin_pid" ]]; then
        printf 'The KWin session changed during smoke setup. Rerun after Anland settles.\n' >&2
        exit 1
    fi
fi

{
    cat <<'GUEST'
set -euo pipefail
export LC_ALL=C
set -x
set -a
source /etc/mmga/graphics.env
set +a
case $4 in
    default) unset PANVK_KBASE_DRI3 ;;
    shm) export PANVK_KBASE_DRI3=0 ;;
    dmabuf) export PANVK_KBASE_DRI3=1 ;;
esac
export XDG_RUNTIME_DIR=/run/mmga-droidspaces-desktop/wayland WAYLAND_DISPLAY=wayland-0
export XDG_CURRENT_DESKTOP=KDE MESA_LOADER_DRIVER_OVERRIDE=zink GALLIUM_DRIVER=zink
if [[ $3 != unspecified ]]; then
    icd_path=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["ICD"]["library_path"])' "$VK_DRIVER_FILES")
    [[ $icd_path == /opt/mmga/mesa-27/lib/aarch64-linux-gnu/libvulkan_panfrost.so ]]
    printf '%s  %s\n' "$3" "$icd_path" | sha256sum --strict --check
fi
test -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY"
test "$(id -un)" = MMGA
if [[ $1 == release ]]; then
    for association in x-scheme-handler/http x-scheme-handler/https text/html; do
        test "$(xdg-mime query default "$association")" = firefox.desktop
    done
fi
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
timeout 12s vulkaninfo --summary | tee "$work/vulkan"
grep -Eq 'deviceName[[:blank:]]*=[[:blank:]]*Mali-' "$work/vulkan"
grep -Eq 'driverName[[:blank:]]*=[[:blank:]]*panvk' "$work/vulkan"
timeout 12s eglinfo -B -p wayland | tee "$work/egl"
grep -Eiq 'EGL driver name:[[:blank:]]*zink|OpenGL( (core|compatibility|ES) profile)? renderer:.*zink.*Mali' "$work/egl"
if ! timeout 18s env WAYLAND_DEBUG=client glmark2-wayland --size 640x480 \
        --benchmark build:use-vbo=true:duration=2.0 --frame-end swap \
        >"$work/glmark2" 2>"$work/wayland"; then
    cat "$work/glmark2"
    tail -n 40 "$work/wayland" >&2
    exit 1
fi
cat "$work/glmark2"
grep -Ei 'GL_RENDERER:[[:blank:]]+.*zink.*Mali' "$work/glmark2"
grep -E '^\[build\].*FPS:[[:blank:]]*[1-9][0-9]*' "$work/glmark2"
awk '/ -> wl_surface[@#][0-9]+\.attach\(wl_buffer[@#][0-9]+,/ {buffers++}
     / -> wl_surface[@#][0-9]+\.commit\(\)/ {commits++}
     / -> zwp_linux_buffer_params_v1[@#][0-9]+\.create(_immed)?\(/ {dma_bufs++}
     END {
         printf "WAYLAND_BUFFER_ATTACHES=%d COMMITS=%d DMA_BUF_CREATES=%d\n", buffers, commits, dma_bufs
         exit !(buffers >= 2 && commits >= 2)
     }' "$work/wayland"
if [[ $4 == shm || $4 == dmabuf ]]; then
    awk -v required="$4" -f /dev/stdin "$work/wayland" <<'CHECK_TRANSPORT'
GUEST
    cat "$repo/scripts/check-wayland-buffer-transport.awk"
    cat <<'GUEST'
CHECK_TRANSPORT
fi
timeout 12s clinfo -l | tee "$work/cl"
grep -iq clvk "$work/cl"
grep -iq Mali "$work/cl"
export OCL_ICD_VENDORS=/etc/OpenCL/vendors/mmga-clvk.icd
timeout 25s /usr/libexec/mmga/opencl-vector-add "$work/vector-add.bin" | tee "$work/vector-add"
grep -Eq '^OPENCL_DEVICE=Mali' "$work/vector-add"
grep -Fx 'VECTOR_ADD_RESULT=PASS' "$work/vector-add"
sha256sum "$work/vector-add.bin"
GUEST
} | run_guest MMGA 105s graphics-opencl.txt "$transport"

run_guest MMGA 25s audio.txt <<'GUEST'
set -euo pipefail
export LC_ALL=C XDG_RUNTIME_DIR=/run/mmga-droidspaces-desktop/wayland
test -S "$XDG_RUNTIME_DIR/pipewire-0"
test -S "$XDG_RUNTIME_DIR/pulse/native"
timeout 5s pactl list short sinks
sources=$(timeout 5s pactl list short sources)
printf '%s\n' "$sources"
awk '$2 == "anland-mic" { found=1 } END { exit !found }' <<<"$sources"
sink=$(timeout 5s pactl get-default-sink)
printf 'Default audio sink: %s\n' "$sink"
test "$sink" = anland-speaker
GUEST

run_guest MMGA 125s media.txt <<'GUEST'
set -euo pipefail
export LC_ALL=C
set -x
socket=/run/mmga-vaapi/termux-va.sock
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
test -S "$socket"
va=(mmga-vaapi "$socket")
timeout 12s "${va[@]}" vainfo --display drm --device /dev/mali0 | tee "$work/vainfo"
grep -Ei 'VAProfileH264(Main|High).*VAEntrypointVLD' "$work/vainfo"
grep -Ei 'VAProfileH264(Main|High).*VAEntrypointEncSlice' "$work/vainfo"
ffmpeg=(ffmpeg -hide_banner -nostdin -loglevel error -xerror)
timeout 24s "${va[@]}" "${ffmpeg[@]}" -vaapi_device /dev/mali0 \
    -f lavfi -i testsrc2=size=1280x720:rate=30 -vf format=nv12,hwupload \
    -frames:v 30 -c:v h264_vaapi -profile:v main -b:v 3M -rc_mode CBR -g 30 -bf 0 \
    -f h264 "$work/encoded.h264"
timeout 18s "${ffmpeg[@]}" -f h264 -framerate 30 -i "$work/encoded.h264" \
    -vf format=nv12 -an -c:v rawvideo -f framemd5 "$work/software.md5"
timeout 24s "${va[@]}" "${ffmpeg[@]}" -vaapi_device /dev/mali0 \
    -hwaccel vaapi -hwaccel_output_format vaapi -f h264 -framerate 30 -i "$work/encoded.h264" \
    -vf hwdownload,format=nv12 -an -c:v rawvideo -f framemd5 "$work/vaapi.md5"
test "$(grep -c '^0,' "$work/vaapi.md5")" = 30
diff -u <(awk -F, '/^0,/ {print $6}' "$work/software.md5") \
    <(awk -F, '/^0,/ {print $6}' "$work/vaapi.md5")
sha256sum "$work/encoded.h264" "$work/vaapi.md5"
GUEST

printf '%s\n' 'MMGA v2 runtime smoke checks passed.'
