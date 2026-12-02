#!/usr/bin/env bash
set -euo pipefail

if (( $# > 2 )) || [[ ${1:-} == --help ]]; then
    printf 'Usage: %s [ADB_SERIAL_OR_HOST:PORT [MESA_DEB]]\n' "${0##*/}"
    exit "$(( $# > 2 ? 2 : 0 ))"
fi

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
serial=${1:-127.0.0.1:5555}
if [[ $serial == *:* ]]; then
    adb connect "$serial" >&2
fi
if ! uid=$(adb -s "$serial" shell 'id -u'); then
    exit 1
fi
work=$(mktemp -d)
remote_dir=
cleanup() {
    if [[ -n $remote_dir ]]; then
        adb -s "$serial" shell "rm -rf -- '$remote_dir'" >/dev/null || true
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

if (( $# == 2 )); then
    bash "$repo/scripts/make-mmga-v2-driver-catalog.sh" "$2" >"$work/drivers.tsv"
else
    printf '%s\n' '# mmga-driver-catalog-v1' >"$work/drivers.tsv"
fi
remote='/system/bin/sh -s'
if "$repo/scripts/build-mmga-v2-capabilities.sh" --probe-only "$work/kbase-query"; then
    candidate=$(adb -s "$serial" shell -T 'mktemp -d /data/local/tmp/mmga-kbase.XXXXXXXX')
    if [[ ! $candidate =~ ^/data/local/tmp/mmga-kbase\.[[:alnum:]]{8}$ ]]; then
        printf 'Unexpected Android temporary directory.\n' >&2
        exit 1
    fi
    remote_dir=$candidate
    adb -s "$serial" push "$work/kbase-query" "$remote_dir/kbase-query" >&2
    adb -s "$serial" shell -T "chmod 755 '$remote_dir/kbase-query'"
    remote+=" -- $remote_dir/kbase-query"
fi
if [[ ${uid%$'\r'} != 0 ]]; then
    remote="su -c '$remote'"
fi
module=$repo/android/mmga-capabilities
adb -s "$serial" shell -T "$remote" <"$module/probe.sh" |
    awk -f "$module/classify.awk" phase=profiles "$module/profiles.tsv" \
        phase=drivers "$work/drivers.tsv" phase=report -
