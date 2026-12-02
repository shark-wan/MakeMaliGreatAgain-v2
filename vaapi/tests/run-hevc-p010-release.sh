#!/usr/bin/env bash
# Qualify HEVC Main 10 through the installed KernelSU daemon and Ubuntu VA package.
set -euo pipefail
export LC_ALL=C
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
source "$repo/scripts/opd2407-fault-boot.sh"

serial=127.0.0.1:5555
if [[ ${1-} == --serial && $# -ge 2 ]]; then serial=$2; shift 2; fi
if [[ $# != 3 || ! ${1-} =~ ^[[:alnum:]][[:alnum:]_-]*$ ]]; then
    printf 'Usage: %s [--serial ADB_SERIAL] CONTAINER FIXTURE_DIR NEW_EVIDENCE_DIR\n' "${0##*/}" >&2
    exit 2
fi
container=$1 fixtures=$(realpath -e -- "$2")
umask 077
mkdir -- "$3"
out=$(realpath -e -- "$3")
(cd -- "$fixtures" && sha256sum --strict -c SHA256SUMS) >"$out/fixture-check.log"
ffmpeg -hide_banner -loglevel error -nostdin -xerror -i "$fixtures/hevc-main10.mp4" \
    -map 0:v:0 -c:v copy -bsf:v hevc_mp4toannexb -f hevc "$out/main10.hevc"
reference=$(sha256sum <"$fixtures/chart.p010le")
reference=${reference%% *}
[[ $reference == 5c179bf502c496869d7da9c99a6f7566295826e80524d412d07b962595476ef8 ]]

adb=(adb -s "$serial")
if [[ $serial == *:* ]]; then timeout 8s adb connect "$serial" >&2; fi
use_su=0
android() {
    local limit=$1 command=$2
    if (( use_su )); then command="su -c '${command//\'/\'\\\'\'}'"; fi
    timeout -k 2s "$limit" "${adb[@]}" shell -T "$command"
}
if [[ $(android 8s 'id -u') != 0 ]]; then use_su=1; fi
[[ $(android 8s 'id -u') == 0 ]]
boot=$(android 5s 'cat /proc/sys/kernel/random/boot_id')
mmga_require_gpu_boot "$boot"
cli=$(android 5s 'for cli in /data/local/Droidspaces/bin/droidspaces /data/local/droidspaces/bin/droidspaces; do if test -x "$cli"; then printf "%s\n" "$cli"; exit; fi; done; exit 1')
case $cli in /data/local/Droidspaces/bin/droidspaces|/data/local/droidspaces/bin/droidspaces) ;; *) exit 1;; esac
pid=$(android 5s "$cli --name=$container pid")
[[ $pid =~ ^[1-9][0-9]+$ ]]
pidns=$(android 5s "stat -Lc %i /proc/$pid/ns/pid")
[[ $pidns =~ ^[0-9]+$ ]]
same_target="test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot' &&
    test \"\$('$cli' --name=$container pid)\" = '$pid' &&
    test \"\$(stat -Lc %i /proc/$pid/ns/pid)\" = '$pidns'"
guest() { android "$1" "$same_target && exec '$cli' --name=$container --user=root --stdin run -- $2"; }

stage=
cleanup() {
    local status=$?
    trap - EXIT
    trap '' HUP INT TERM
    if [[ $stage =~ ^/run/mmga-p010\.[[:alnum:]]{8}$ ]]; then
        guest 6s "/bin/rm -r -- '$stage'" >>"$out/cleanup.log" 2>&1 || status=1
    fi
    mmga_finish_gpu_guard || status=1
    printf 'Installed P010 evidence in %s (exit %s)\n' "$out" "$status"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
mmga_start_gpu_guard "$serial" "$boot" "$out"

module=/data/adb/modules/mmga_v2/components/media
log=$module/run/daemon.log
payload=$module/payload/termux-va
socket_check="stat -Lc '%d:%i:%a:%u:%g' '/proc/$pid/root/run/mmga-vaapi/termux-va.sock'"
android 10s "$same_target && /system/bin/sh '$module/boot-completed.sh' --probe" >"$out/service-probe.log"
grep -Fq 'Configured HEVC P010 decoder: c2.mtk.hevc.decoder.' "$out/service-probe.log"
android 5s "$same_target && $socket_check" >"$out/socket-before.txt"
daemon=$(android 5s "for candidate in \$(pidof termux-va); do
    if test /proc/\$candidate/exe -ef '$payload'; then printf '%s\n' \"\$candidate\"; fi
done")
[[ $daemon =~ ^[1-9][0-9]+$ ]]
android 5s "$same_target && test /proc/$daemon/exe -ef '$payload' &&
    sha256sum /proc/$daemon/exe &&
    tr '\\000' '\\n' </proc/$daemon/environ | grep '^TERMUX_VA_HEVC_P010_DECODER='" >"$out/daemon-runtime.txt"
grep -qx '2597c87b955a7ca6b46c23423d6a2a275324246173d52693510f04d6e16b098d  /proc/'"$daemon"'/exe' "$out/daemon-runtime.txt"
grep -qx 'TERMUX_VA_HEVC_P010_DECODER=c2.mtk.hevc.decoder' "$out/daemon-runtime.txt"

stage=$(guest 10s '/bin/bash -s' <<'GUEST'
set -euo pipefail
. /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 26.04 && $(dpkg --print-architecture) == arm64 ]]
test -S /run/mmga-vaapi/termux-va.sock
mktemp -d /run/mmga-p010.XXXXXXXX
GUEST
)
[[ $stage =~ ^/run/mmga-p010\.[[:alnum:]]{8}$ ]]
guest 8s "/bin/bash -c 'cat >\"\$1/main10.hevc\"' -- '$stage'" <"$out/main10.hevc"
start=$(android 5s "stat -c '%d:%i:%s' '$log'")
[[ $start =~ ^[0-9]+:[0-9]+:[0-9]+$ ]]
guest 34s "/bin/bash -s -- '$stage' '$reference'" >"$out/guest.log" 2>&1 <<'GUEST'
set -euo pipefail
stage=$1 reference=$2
socket=/run/mmga-vaapi/termux-va.sock
version=$(dpkg-query -W -f='${Version}' mmga-vaapi)
[[ $version == '27.0.0~devel+git07cd3a1-8' ]]
printf '%s\n' "$version"
sha256sum -c /usr/share/doc/mmga-vaapi/runtime.sha256
printf '%s  %s\n' 6849e652bacf7e824e08f0fb40a65b9de2c09076757a7c1e254ef583280e4125 \
    /usr/lib/aarch64-linux-gnu/mmga-vaapi/dri/libgallium_drv_video.so | sha256sum -c -
chgrp MMGA "$stage"
chmod 0750 "$stage"
chmod 0644 "$stage/main10.hevc"
install -d -m 0700 -o MMGA -g MMGA "$stage/work"
as_mmga() {
    setpriv --reuid=MMGA --regid=MMGA --init-groups -- \
        env -i PATH=/usr/bin:/bin LC_ALL=C HOME=/home/MMGA XDG_RUNTIME_DIR="$stage/work" \
        "$@"
}
as_mmga mmga-vaapi "$socket" vainfo --display drm --device /dev/mali0 >"$stage/vainfo-default.log" 2>&1
as_mmga TERMUX_VA_HEVC_P010=1 mmga-vaapi "$socket" vainfo --display drm --device /dev/mali0 >"$stage/vainfo-p010.log" 2>&1
cat "$stage/vainfo-default.log" "$stage/vainfo-p010.log"
grep -Eq 'VAProfileHEVCMain[[:space:]]*:.*VAEntrypointVLD' "$stage/vainfo-default.log"
if grep -Fq VAProfileHEVCMain10 "$stage/vainfo-default.log"; then
    printf 'HEVC Main 10 is advertised without guest opt-in.\n' >&2
    exit 1
fi
grep -Eq 'VAProfileHEVCMain10[[:space:]]*:.*VAEntrypointVLD' "$stage/vainfo-p010.log"
for shm in 0 1; do
    output=$stage/work/main10-$shm.p010le
    as_mmga TERMUX_VA_HEVC_P010=1 TERMUX_VA_SHM_ON_CONTROL="$shm" DMD_WANT_SHM="$shm" \
        timeout -k 2s 13s mmga-vaapi "$socket" ffmpeg -hide_banner -nostdin -xerror \
        -vaapi_device /dev/mali0 -hwaccel vaapi -hwaccel_output_format vaapi \
        -c:v hevc -threads 1 -i "$stage/main10.hevc" -map 0:v:0 \
        -vf hwdownload,format=p010le -pix_fmt p010le -fps_mode passthrough \
        -c:v rawvideo -threads:v 1 -f rawvideo "$output"
    [[ $(stat -c %s "$output") == 1474560 ]]
    printf '%s  %s\n' "$reference" "$output" | sha256sum --strict -c -
done
GUEST
mmga_check_gpu_guard
android 7s "$same_target && test /proc/$daemon/exe -ef '$payload' &&
    test \"\$(stat -c '%d:%i' '$log')\" = '${start%:*}' &&
    {
        for attempt in 1 2 3 4 5 6 7 8 9 10; do
            lines=\$(tail -c +$(( ${start##*:} + 1 )) '$log') || exit 1
            [ \"\$(printf '%s\\n' \"\$lines\" | grep -c 'session end.*30 frames out')\" -ge 2 ] && break
            sleep 0.2
        done
        printf '%s\\n' \"\$lines\"
    }" >"$out/codec.log"
android 5s "$same_target && $socket_check" >"$out/socket-after.txt"
cmp "$out/socket-before.txt" "$out/socket-after.txt"
python3 "$repo/vaapi/tests/check-hevc-p010-release.py" "$out/codec.log" >"$out/results.tsv"
cat "$out/results.tsv"
