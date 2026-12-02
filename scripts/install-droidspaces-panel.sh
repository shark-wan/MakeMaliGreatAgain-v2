#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 1 || $EUID != 0 ]]; then
    printf 'Usage as root: %s ROOTFS\n' "${0##*/}" >&2
    exit 2
fi

root=$(realpath -e -- "$1")
project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
[[ $root != / && -x $root/opt/mmga/bin/start-anland-plasma ]]
install -Dm0755 "$project/scripts/start-anland-plasma.sh" \
    "$root/usr/local/libexec/mmga-start-anland-plasma"
install -Dm0755 "$project/rootfs/opd2407/mmga-droidspaces-desktop" \
    "$root/usr/local/sbin/mmga-droidspaces-desktop"
install -Dm0644 "$project/rootfs/opd2407/mmga-droidspaces-desktop.service" \
    "$root/etc/systemd/system/mmga-droidspaces-desktop.service"
systemctl --root="$root" enable mmga-droidspaces-desktop.service
