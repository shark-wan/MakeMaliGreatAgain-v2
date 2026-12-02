#!/usr/bin/env bash
# Check the private VA DSO against an isolated Android MediaCodec daemon.
set -euo pipefail
export LC_ALL=C
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
source "$repo/scripts/opd2407-fault-boot.sh"

serial=127.0.0.1:5555
if [[ ${1-} == --serial && $# -ge 2 ]]; then serial=$2; shift 2; fi
if [[ $# != 6 || ! ${1-} =~ ^[[:alnum:]][[:alnum:]_-]*$ ]]; then
    printf 'usage: %s [--serial DEVICE] CONTAINER CANDIDATE_DAEMON VA_BUILD_DIR FIXTURE_DIR HEVC_MAIN_8BIT NEW_OUTPUT_DIR\n' "${0##*/}" >&2
    exit 2
fi
container=$1
daemon=$(realpath -e -- "$2")
build=$(realpath -e -- "$3")
fixtures=$(realpath -e -- "$4")
main8=$(realpath -e -- "$5")
umask 077
mkdir -- "$6"
out=$(realpath -e -- "$6")
lib=$build/stage/usr/lib/aarch64-linux-gnu
(cd -- "$fixtures" && sha256sum -c --strict SHA256SUMS) >"$out/fixture-check.log"
grep -Fx 'hevc_p010=1' "$build/build-inputs.txt"
cp -- "$build/build-inputs.txt" "$out/build-inputs.txt"

mkdir -m 0755 "$out/guest-input"
payload=$out/guest-input
install -m 0644 -- "$daemon" "$out/termux-va"
install -m 0644 -- "$lib/dri/libgallium_drv_video.so" "$payload/termuxva_drv_video.so"
install -m 0644 -- "$lib/libtva_drm_shim_wayland.so" "$payload/libtva_drm_shim_wayland.so"
install -m 0644 -- "$main8" "$payload/main8.hevc"
ffmpeg -hide_banner -loglevel error -nostdin -xerror -i "$fixtures/hevc-main10.mp4" \
    -map 0:v:0 -c:v copy -bsf:v hevc_mp4toannexb -f hevc "$payload/main10.hevc"
chmod 0644 "$payload/main10.hevc"

[[ $(ffprobe -v error -select_streams v:0 -show_entries stream=profile -of csv=p=0 "$main8") == Main ]]
for variant in main8 main10; do
    ffprobe -v error -select_streams v:0 -count_frames \
        -show_entries stream=profile,width,height,nb_read_frames -of default=noprint_wrappers=1 \
        "$payload/$variant.hevc" >"$out/$variant.ffprobe"
    grep -Fx 'nb_read_frames=30' "$out/$variant.ffprobe"
done
ffmpeg -hide_banner -loglevel error -nostdin -xerror -threads 1 -c:v hevc -i "$main8" \
    -map 0:v:0 -fps_mode passthrough -pix_fmt nv12 -c:v rawvideo -threads:v 1 \
    -f rawvideo "$out/main8.reference"
install -m 0644 -- "$fixtures/chart.p010le" "$out/main10.reference"
(cd -- "$payload" && sha256sum -- *.hevc *.so) >"$out/guest-input.sha256"
(cd -- "$out" && sha256sum -- termux-va *.reference guest-input/*) >"$out/inputs.sha256"

adb=(adb -s "$serial")
if [[ $serial == *:* ]]; then timeout 8s adb connect "$serial" >&2; fi
use_su=0
root_command() {
    local command=$1
    if (( use_su )); then
        command="su -c '${command//\'/\'\\\'\'}'"
    fi
    printf '%s' "$command"
}
android() { timeout -k 2s "$1" "${adb[@]}" shell -n -T "$(root_command "$2")"; }
stream_android() { timeout -k 2s "$1" "${adb[@]}" shell -T "$(root_command "$2")"; }
if [[ $(android 8s 'id -u') != 0 ]]; then use_su=1; fi
[[ $(android 8s 'id -u') == 0 ]] || { printf 'Android root access is required.\n' >&2; exit 1; }
model=$(android 5s 'getprop ro.product.model')
sdk=$(android 5s 'getprop ro.build.version.sdk')
if [[ $model != OPD2407 || ! $sdk =~ ^[0-9]+$ ]] || (( sdk < 36 )); then
    printf 'The c2.mtk.hevc.decoder P010 experiment requires OPD2407 with API 36 or newer.\n' >&2
    exit 1
fi
boot=$(android 5s 'cat /proc/sys/kernel/random/boot_id')
mmga_require_gpu_boot "$boot"
cli=$(android 5s 'for cli in /data/local/Droidspaces/bin/droidspaces /data/local/droidspaces/bin/droidspaces; do if test -x "$cli"; then printf "%s\n" "$cli"; exit; fi; done; exit 1')
case $cli in /data/local/Droidspaces/bin/droidspaces|/data/local/droidspaces/bin/droidspaces) ;; *) exit 1 ;; esac
target=$(android 5s "$cli --name=$container pid")
[[ $target =~ ^[1-9][0-9]+$ ]]
pidns=$(android 5s "stat -Lc %i /proc/$target/ns/pid")
mntns=$(android 5s "stat -Lc %i /proc/$target/ns/mnt")
[[ $pidns =~ ^[0-9]+$ && $mntns =~ ^[0-9]+$ ]]
same_boot="test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot'"
same_target="$same_boot && test \"\$('$cli' --name=$container pid)\" = '$target' &&
    test \"\$(stat -Lc %i /proc/$target/ns/pid)\" = '$pidns' &&
    test \"\$(stat -Lc %i /proc/$target/ns/mnt)\" = '$mntns'"
guest_root=/proc/$target/root
android 8s "$same_target && {
    getprop ro.product.model
    getprop ro.build.version.sdk
    printf 'android_build=%s\n' \"\$(getprop ro.build.fingerprint)\"
    printf 'boot=%s\ncontainer=%s\npid=%s\npidns=%s\nmntns=%s\n' '$boot' '$container' '$target' '$pidns' '$mntns'
    cat '$guest_root/etc/os-release'
    readlink /proc/self/ns/time
    stat -Lc '%d:%i:%a:%u:%g' '$guest_root/run/mmga-vaapi/termux-va.sock'
}" >"$out/device-before.log"

remote=
stage=
daemon_job=
stop_daemon() {
    local ret=0
    if [[ -n $daemon_job ]]; then
        android 8s "$same_boot && {
            pid=\$(cat '$remote/pid') || exit 1
            case \$pid in ''|0*|1|*[!0-9]*) exit 1;; esac
            if test /proc/\$pid/exe -ef '$remote/termux-va'; then
                kill -TERM \"\$pid\" || exit 1
                for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
                    test /proc/\$pid/exe -ef '$remote/termux-va' || exit 0
                    sleep 0.2
                done
                if test /proc/\$pid/exe -ef '$remote/termux-va'; then kill -KILL \"\$pid\"; fi
                exit 1
            fi
        }" || ret=$?
        if (( ret == 0 )); then
            wait "$daemon_job" || ret=$?
        else
            kill "$daemon_job" 2>/dev/null || true
            wait "$daemon_job" 2>/dev/null || true
        fi
    fi
    daemon_job=
    return "$ret"
}
cleanup() {
    local status=$?
    trap - EXIT
    trap '' HUP INT TERM
    set +e
    {
        stop_daemon || status=1
        if [[ $remote =~ ^/data/local/tmp/mmga-p010\.[[:alnum:]]{6}$ ]]; then
            android 6s "$same_boot && test -f '$remote/daemon.log' && cat '$remote/daemon.log'" >"$out/daemon.log"
            android 6s "$same_boot && rm -r -- '$remote'" || status=1
        fi
        if [[ $stage =~ ^/var/tmp/mmga-p010\.[[:alnum:]]{8}$ ]]; then
            android 6s "$same_target && rm -r -- '$guest_root$stage'" || status=1
        fi
        mmga_finish_gpu_guard || status=1
    } >>"$out/cleanup.log" 2>&1
    printf 'P010 MediaCodec evidence %s (exit %s)\n' "$out" "$status"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

mmga_start_gpu_guard "$serial" "$boot" "$out"
remote=$(android 5s "$same_target && umask 077 && mktemp -d /data/local/tmp/mmga-p010.XXXXXX")
[[ $remote =~ ^/data/local/tmp/mmga-p010\.[[:alnum:]]{6}$ ]]
stage=$(stream_android 10s "$same_target &&
    exec '$cli' --name=$container --user=root --stdin run -- /bin/bash -s" <<'GUEST'
set -euo pipefail
. /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 26.04 && $(dpkg --print-architecture) == arm64 ]]
[[ $(id -u MMGA) != 0 ]]
test -S /run/mmga-vaapi/termux-va.sock
mktemp -d /var/tmp/mmga-p010.XXXXXXXX
GUEST
)
[[ $stage =~ ^/var/tmp/mmga-p010\.[[:alnum:]]{8}$ ]]

stream_guest() {
    stream_android "$1" "$same_target &&
        exec '$cli' --name=$container --user=root --stdin run -- $2"
}
tar -cf - -C "$payload" . |
    stream_guest 15s "/usr/bin/tar --no-same-owner -xf - -C '$stage'"
stream_guest 15s "/bin/bash -s -- '$stage'" >"$out/guest-preflight.log" <<'GUEST'
set -euo pipefail
stage=$1
chgrp MMGA "$stage"
chmod 0750 "$stage"
install -d -m 0750 -o root -g MMGA "$stage/ipc"
install -d -m 0700 -o MMGA -g MMGA "$stage/work"
printf 'client_gid=%s\n' "$(id -g MMGA)"
readlink /proc/self/ns/time
ffmpeg -version | sed -n '1p'
stat -Lc '%d:%i:%a:%u:%g' /run/mmga-vaapi/termux-va.sock
cd -- "$stage"
sha256sum -- *.hevc *.so
GUEST
grep -Fxf "$out/guest-input.sha256" "$out/guest-preflight.log" | cmp - "$out/guest-input.sha256"
guest_gid=$(sed -n 's/^client_gid=\([1-9][0-9]*\)$/\1/p' "$out/guest-preflight.log")
[[ $guest_gid =~ ^[1-9][0-9]*$ ]]
stream_android 14s "$same_target && umask 077 && cat >'$remote/termux-va'" <"$out/termux-va"
expected_sha=$(awk '$2 == "termux-va" {print $1}' "$out/inputs.sha256")
android 8s "$same_target && cd '$remote' && chmod 0700 termux-va &&
    printf '%s  termux-va\n' '$expected_sha' | sha256sum -c -" >"$out/transfer.log"

candidate_decoder=c2.mtk.hevc.decoder
ipc=$guest_root$stage/ipc
android 120s "$same_target && {
    printf '%s\n' \"\$\$\" >'$remote/pid' &&
    TERMUX_VA_HEVC_P010_DECODER=$candidate_decoder TERMUX_VA_DECODER_TIMING=1 \
        exec '$remote/termux-va' --sock '$ipc' -v -t >'$remote/daemon.log' 2>&1
}" >"$out/android-daemon-adb.log" 2>&1 &
daemon_job=$!
daemon_pid=$(android 8s "$same_target && {
    for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        if test -S '$ipc/termux-va.sock' && test -s '$remote/pid'; then
            pid=\$(cat '$remote/pid') || exit 1
            case \$pid in ''|0*|1|*[!0-9]*) exit 1;; esac
            if test /proc/\$pid/exe -ef '$remote/termux-va'; then
                chown '0:$guest_gid' '$ipc/termux-va.sock' &&
                    chmod 0660 '$ipc/termux-va.sock' || exit 1
                printf '%s\n' \"\$pid\"
                exit
            fi
        fi
        sleep 0.2
    done
    exit 1
}")
[[ $daemon_pid =~ ^[1-9][0-9]+$ ]]
android 5s "$same_target && readlink /proc/$daemon_pid/ns/time" >"$out/daemon-time-namespace.txt"
guest_time=$(sed -n 's/^time:\[\([0-9]*\)\]$/\1/p' "$out/guest-preflight.log")
[[ -n $guest_time && $(cat "$out/daemon-time-namespace.txt") == "time:[$guest_time]" ]]

printf 'profile\ttransport\tsession\tframes\tcodec_eos\tsha256\n' >"$out/results.tsv"
failure=0
for variant in main10 main8; do
    for transport in inline control-shm; do
        mmga_check_gpu_guard
        label=$variant-$transport
        first_line=$(android 5s "$same_target && wc -l <'$remote/daemon.log'")
        first_line=${first_line//[[:space:]]/}
        [[ $first_line =~ ^[0-9]+$ ]]
        run_status=0
        stream_guest 25s "/bin/bash -s -- '$stage' '$variant' '$transport'" \
            >"$out/$label.guest.log" 2>&1 <<'GUEST' || run_status=$?
set -euo pipefail
stage=$1 variant=$2 transport=$3
p010=0 format=nv12
if [[ $variant == main10 ]]; then p010=1 format=p010le; fi
shm=0
if [[ $transport == control-shm ]]; then shm=1; fi
export LC_ALL=C HOME=/home/MMGA USER=MMGA LOGNAME=MMGA XDG_RUNTIME_DIR=$stage/work
exec timeout -k 2s 18s setpriv --reuid=MMGA --regid=MMGA --init-groups -- \
    env -i PATH=/usr/bin:/bin LC_ALL=C HOME="$HOME" USER="$USER" LOGNAME="$LOGNAME" \
    XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" LIBVA_DRIVER_NAME=termuxva LIBVA_DRIVERS_PATH="$stage" TERMUX_VA_BRIDGE=1 \
    TERMUX_VA_GPU_BACKEND=sw LD_PRELOAD="$stage/libtva_drm_shim_wayland.so" \
    TERMUX_VA_SOCKET="$stage/ipc/termux-va.sock" TERMUX_VA_HEVC_P010="$p010" \
    TERMUX_VA_SHM_ON_CONTROL="$shm" DMD_WANT_SHM="$shm" TERMUX_VA_DECODER_TIMING=1 \
    ffmpeg -hide_banner -nostdin -v verbose -xerror \
    -vaapi_device /dev/mali0 -hwaccel vaapi -hwaccel_output_format vaapi \
    -c:v hevc -threads 1 -i "$stage/$variant.hevc" -map 0:v:0 \
    -vf "hwdownload,format=$format" -pix_fmt "$format" -fps_mode passthrough \
    -c:v rawvideo -threads:v 1 -f rawvideo "$stage/work/$variant-$transport.raw"
GUEST
        printf '%s\n' "$run_status" >"$out/$label.exit"
        android 8s "$same_target && {
            for attempt in 1 2 3 4 5 6 7 8 9 10; do
                tail -n +$((first_line + 1)) '$remote/daemon.log' | grep -q 'session end' && break
                sleep 0.2
            done
            tail -n +$((first_line + 1)) '$remote/daemon.log'
        }" >"$out/$label.daemon.log"
        if (( run_status != 0 )); then failure=1; continue; fi
        mmga_check_gpu_guard
        android 15s "$same_target && cat '$guest_root$stage/work/$label.raw'" >"$out/$label.raw"
        if ! cmp -- "$out/$variant.reference" "$out/$label.raw"; then failure=1; continue; fi
        if ! session=$(python3 "$repo/vaapi/tests/check-hevc-p010-session.py" \
                        "$out/$label.daemon.log" "$variant" "$transport" "$candidate_decoder"); then
            failure=1
            continue
        fi
        digest=$(sha256sum -- "$out/$label.raw")
        printf '%s\t%s\t%s\t%s\n' "$variant" "$transport" "$session" "${digest%% *}" | tee -a "$out/results.tsv"
    done
done

stop_daemon
mmga_check_gpu_guard
android 8s "$same_target && stat -Lc '%d:%i:%a:%u:%g' '$guest_root/run/mmga-vaapi/termux-va.sock'" >"$out/stock-socket-after.txt"
tail -1 "$out/device-before.log" | cmp - "$out/stock-socket-after.txt"
exit "$failure"
