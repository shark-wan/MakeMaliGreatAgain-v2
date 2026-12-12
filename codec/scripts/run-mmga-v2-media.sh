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
source "$repo/scripts/mmga-v2-media-session.sh"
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
mmga_connect "$out/android.tsv"
mmga_media_session /run/mmga-media "Ubuntu media"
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

mmga_start_gpu_guard "$serial" "$boot" "$out"
begin=$(codec_offset)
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
end=$(codec_offset)
mkdir -- "$out/guest"
copy_status=0
device 40s "$cli --name=$container --user=root run -- /usr/bin/tar -cf - -C $stage/work results" |
    tar -xf - -C "$out/guest" || copy_status=$?
printf '%s\n' "$copy_status" >"$out/copy-exit.txt"
mmga_codec_log "$begin" "$end" "$out/codec.log"
verification_status=0
python3 "$repo/codec/scripts/verify-mmga-v2-media.py" "$out" || verification_status=$?
((run_status == 0)) || exit "$run_status"
((copy_status == 0)) || exit "$copy_status"
exit "$verification_status"
