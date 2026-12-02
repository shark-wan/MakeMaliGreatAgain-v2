#!/usr/bin/env bash
# Prepare Droidspaces' dedicated writable host directory before import.
set -euo pipefail

if (( $# > 1 )) || [[ ${1:-} == --help ]]; then
    printf 'Usage: %s [ADB_SERIAL_OR_HOST:PORT]\n' "${0##*/}"
    exit "$(( $# > 1 ? 2 : 0 ))"
fi
serial=${1:-127.0.0.1:5555}
if [[ $serial == *:* ]]; then
    timeout 10s adb connect "$serial"
fi
adb=(adb -s "$serial" shell -T)
remote_uid=$(timeout 10s "${adb[@]}" 'id -u')
root_sh='/system/bin/sh -s'
if [[ ${remote_uid%$'\r'} != 0 ]]; then root_sh="su -c '$root_sh'"; fi

timeout -k 2s 20s "${adb[@]}" "$root_sh" <<'ANDROID'
set -eu
test "$(id -u)" = 0
downloads=/data/media/0/Download
share=$downloads/MMGA
if [ ! -d "$downloads" ] || [ -L "$downloads" ] || [ -L "$share" ]; then
    printf 'Expected the Android user 0 Download directory and a non-symlink share.\n' >&2
    exit 1
fi
if [ ! -e "$share" ]; then
    mkdir -m 0700 "$share"
    if ! { chown 1023:1023 "$share" && chmod 2770 "$share" && restorecon "$share"; }; then
        rmdir "$share"
        exit 1
    fi
fi
if [ ! -d "$share" ] || [ "$(stat -c '%a:%u:%g' "$share")" != 2770:1023:1023 ]; then
    printf 'Expected %s with mode 2770 and owner/group 1023:1023.\n' "$share" >&2
    exit 1
fi
ls -Zd "$share"
ANDROID
