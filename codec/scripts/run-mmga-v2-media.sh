#!/usr/bin/env bash
# Qualify the installed bridge and correlate its Android log with guest tests.
set -euo pipefail

usage() {
    printf 'Usage: %s [--serial ADB_SERIAL] CONTAINER FIXTURE_DIR NEW_EVIDENCE_DIR\n' "${0##*/}"
}

serial=127.0.0.1:5555
if [[ ${1:-} == --serial && $# -ge 2 ]]; then
    serial=$2
    shift 2
fi
if [[ ${1:-} == --help ]]; then usage; exit; fi
if (( $# != 3 )) || [[ ! $1 =~ ^[[:alnum:]][[:alnum:]_-]*$ || ! -d $2 ]]; then
    usage >&2
    exit 2
fi
container=$1 fixtures=$(realpath -e -- "$2") out=$3
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
source "$repo/scripts/opd2407-fault-boot.sh"
fixture_names=(avc.h264 hevc.hevc vp9.ivf av1.ivf SHA256SUMS)
for name in "${fixture_names[@]}"; do
    if [[ ! -s $fixtures/$name || ! -f $fixtures/$name || -L $fixtures/$name ]]; then
        printf 'Missing regular fixture: %s\n' "$fixtures/$name" >&2
        exit 2
    fi
done
(cd -- "$fixtures" && sha256sum --strict -c SHA256SUMS)

umask 077
mkdir -- "$out"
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
    if [[ ${remote_uid%$'\r'} != 0 ]]; then command="su -c '$command'"; fi
    timeout -k 2s "$limit" "${adb[@]}" "$command"
}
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
    if [[ $stage =~ ^/run/mmga-media\.[[:alnum:]]{8}$ ]]; then
        if same_container; then
            guest 10s "$stage" >>"$out/cleanup.log" 2>&1 <<'GUEST' || status=1
set -euo pipefail
rm -r -- "$1"
GUEST
        else
            status=1
        fi
    fi
    mmga_finish_gpu_guard || status=1
    printf 'Ubuntu media evidence in %s (exit %s)\n' "$out" "$status"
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
test -S /run/mmga-vaapi/termux-va.sock
mktemp -d /run/mmga-media.XXXXXXXX
GUEST
)
[[ $stage =~ ^/run/mmga-media\.[[:alnum:]]{8}$ ]]
scripts=(codec/scripts/run-v2-vaapi-matrix.sh codec/scripts/run-vaapi-decode-matrix.sh
         clients/mpv/scripts/run-mpv-vaapi-copy.sh)
tar -cf - -C "$repo" "${scripts[@]}" -C "$fixtures" "${fixture_names[@]}" |
    device 22s "$cli --name=$container --user=root --stdin run -- /usr/bin/tar --no-same-owner -xf - -C $stage"
(cd -- "$repo" && sha256sum -- "${scripts[@]}") >"$out/scripts.sha256"
device 10s "$cli --name=$container --user=root --stdin run -- /usr/bin/sha256sum -c -" \
    < <(sed "s|  |  $stage/|" "$out/scripts.sha256") >"$out/scripts-check.txt"

codec_log=/data/adb/modules/mmga_v2/components/media/run/daemon.log
mmga_start_gpu_guard "$serial" "$boot" "$out"
begin=$(device 5s "stat -c %d:%i:%s $codec_log")
[[ $begin =~ ^[0-9]+:[0-9]+:[0-9]+$ ]]
run_status=0
guest 630s "$stage" >"$out/guest.log" 2>&1 <<'GUEST' || run_status=$?
set -euo pipefail
stage=$1
chmod 0755 "$stage"
install -d -m 0700 -o MMGA -g MMGA "$stage/work"
export HOME=/home/MMGA USER=MMGA LOGNAME=MMGA
export XDG_RUNTIME_DIR=$stage/work
export TERMUX_VA_SHM_ON_CONTROL=0
exec timeout -k 3s 620s setpriv --reuid=MMGA --regid=MMGA --init-groups -- \
    "$stage/codec/scripts/run-v2-vaapi-matrix.sh" "$stage" "$stage/work/results"
GUEST
printf '%s\n' "$run_status" >"$out/guest-exit.txt"
same_container
mmga_check_gpu_guard
end=$(device 5s "stat -c %d:%i:%s $codec_log")
mkdir -- "$out/guest"
copy_status=0
device 40s "$cli --name=$container --user=root run -- /usr/bin/tar -cf - -C $stage/work results" |
    tar -xf - -C "$out/guest" || copy_status=$?
printf '%s\n' "$copy_status" >"$out/copy-exit.txt"
if [[ $end =~ ^[0-9]+:[0-9]+:[0-9]+$ && ${begin%:*} == "${end%:*}" &&
      ${begin##*:} -le ${end##*:} ]]; then
    offset=$(( ${begin##*:} + 1 ))
    length=$(( ${end##*:} - ${begin##*:} ))
    device 8s '/system/bin/sh -s' >"$out/codec.log" <<ANDROID
set -eu
test "\$(stat -c %d:%i '$codec_log')" = '${begin%:*}'
tail -c +$offset '$codec_log' | head -c $length
test "\$(stat -c %d:%i '$codec_log')" = '${begin%:*}'
ANDROID
    [[ $(wc -c <"$out/codec.log") -eq $length ]]
else
    printf '%s\n' 'MediaCodec log rotated or truncated during the test.' >&2
    exit 1
fi
verification_status=0
python3 "$repo/codec/scripts/verify-mmga-v2-media.py" "$out" || verification_status=$?
((run_status == 0)) || exit "$run_status"
((copy_status == 0)) || exit "$copy_status"
exit "$verification_status"
