#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 1 || $EUID != 0 ]]; then
    printf 'Run as root: %s ARM64_ROOTFS\n' "${0##*/}" >&2
    exit 2
fi

root=$(realpath -e -- "$1")
[[ $root != / && -d $root/etc/systemd/system && -d $root/home/mmga ]]
project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
src=$project/rootfs/opd2407/full-tools

install -Dm0755 "$src/mmga-usb-manager" "$root/usr/local/bin/mmga-usb-manager"
install -Dm0755 "$src/mmga-usb-manager-backend" "$root/usr/libexec/mmga-usb-manager-backend"
install -Dm0755 "$src/mmga-maintenance" "$root/usr/local/bin/mmga-maintenance"
for name in mmga-usb-manager mmga-maintenance; do
    install -Dm0644 "$src/$name.desktop" "$root/usr/share/applications/$name.desktop"
done
for unit in mmga-usb-mounts.service mmga-usb-manager.socket mmga-usb-manager@.service; do
    install -Dm0644 "$src/$unit" "$root/etc/systemd/system/$unit"
done
systemctl --root="$root" enable mmga-usb-mounts.service mmga-usb-manager.socket
