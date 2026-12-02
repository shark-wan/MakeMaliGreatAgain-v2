#!/usr/bin/env bash
# Repackage the published kde-full archive without re-resolving Debian packages.
set -euo pipefail

if [[ $# != 2 || $2 != *.tar.gz || -e $2 || -L $2 ]]; then
    printf 'Usage: %s PUBLISHED_KDE_FULL.tar.gz NEW_OUTPUT.tar.gz\n' "${0##*/}" >&2
    exit 2
fi
input=$(realpath -e -- "$1")
output=$(realpath -m -- "$2")
project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
profile=$project/rootfs/opd2407/kde-full
preset=$project/rootfs/opd2407/container.config
base_sha=0537715e1f1ebf27b9d245c555e46eb754c70714bdb3404d565acd1a519b3605
[[ $(sha256sum <"$input") == "$base_sha  -" ]] || {
    printf 'The published kde-full archive does not match its pinned SHA-256.\n' >&2
    exit 1
}

work=$(mktemp -d -- "$(dirname -- "$output")/.kde-full.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
service=usr/local/share/dbus-1/services/org.freedesktop.portal.Desktop.service
launcher=usr/local/libexec/mmga-start-desktop-portal
bus=etc/mmga/desktop-session-bus.conf
documents=etc/systemd/system/mmga-desktop-documents.service
dropin=etc/systemd/system/mmga-droidspaces-desktop.service.d/40-document-portal.conf
networkd=usr/lib/systemd/system-generators/mmga-networkd-generator
chromium=etc/chromium.d/mmga-anland
desktop=usr/local/libexec/mmga-start-anland-plasma
panel=usr/local/sbin/mmga-droidspaces-desktop
environment=etc/xdg/plasma-workspace/env/mmga-kde-full.sh
overlay=("$service" "$launcher" "$bus" "$documents" "$dropin" "$networkd" "$chromium" "$desktop")
install -Dm0644 "$profile/portal-desktop.service" "$work/overlay/$service"
install -Dm0755 "$profile/start-desktop-portal" "$work/overlay/$launcher"
install -Dm0644 "$profile/desktop-session-bus.conf" "$work/overlay/$bus"
install -Dm0644 "$profile/mmga-desktop-documents.service" "$work/overlay/$documents"
install -Dm0644 "$profile/40-document-portal.conf" "$work/overlay/$dropin"
install -Dm0755 "$profile/mmga-networkd-generator" "$work/overlay/$networkd"
install -Dm0644 "$profile/chromium-anland" "$work/overlay/$chromium"
install -Dm0755 "$project/scripts/start-anland-plasma.sh" "$work/overlay/$desktop"
install -Dm0755 "$profile/../mmga-droidspaces-desktop" "$work/overlay/$panel"
install -Dm0644 "$profile/plasma-environment.sh" "$work/overlay/$environment"
sh -n "$work/overlay/$launcher"
sh -n "$work/overlay/$networkd"
sh -n "$work/overlay/$chromium"
sh -n "$work/overlay/$panel"
sh -n "$work/overlay/$environment"
bash -n "$work/overlay/$desktop"

# Replace the first tar member with the current import preset. Droidspaces
# reads it from the archive prefix. Both versions fit in one data block.
[[ -s $preset && $(stat -c '%s' "$preset") -le 512 ]]
tar --format=ustar --owner=0 --group=0 --numeric-owner --mode=0644 --mtime=@0 \
    -cf "$work/preset.tar" -C "$(dirname -- "$preset")" container.config
{
    dd if="$work/preset.tar" bs=512 count=2 status=none
    gzip -dc -- "$input" | {
        dd iflag=fullblock bs=512 count=2 of="$work/base-prefix.tar" status=none
        cat
    }
} >"$work/rootfs.tar"
[[ $(tar -tf "$work/base-prefix.tar") == container.config ]]
tar -tf "$work/rootfs.tar" >"$work/members"
[[ $(head -n1 "$work/members") == container.config && $(grep -Fxc container.config "$work/members") == 1 ]]
# Preserve the other tar records, including permissions, links and attributes.
for member in "${overlay[@]}"; do
    if grep -Fxq -e "$member" -e "./$member" "$work/members"; then
        printf 'Overlay path already exists in the base: %s\n' "$member" >&2
        exit 1
    fi
done
replaced=("$panel" "$environment")
for member in "${replaced[@]}"; do
    [[ $(grep -Fxc -e "$member" -e "./$member" "$work/members") == 1 ]]
    grep -Fxq "./$member" "$work/members"
done
tar --delete -f "$work/rootfs.tar" "${replaced[@]/#/.\/}"
overlay+=("${replaced[@]}")
tar --format=posix --pax-option=delete=atime,delete=ctime \
    --owner=0 --group=0 --numeric-owner --mtime=@0 -rf "$work/rootfs.tar" \
    -C "$work/overlay" "${overlay[@]/#/.\/}"
tar -xOf "$work/rootfs.tar" container.config | cmp -- "$preset" -
for member in "${overlay[@]}"; do
    tar -xOf "$work/rootfs.tar" "./$member" | cmp -- "$work/overlay/$member" -
done
gzip -n -1 <"$work/rootfs.tar" >"$work/rootfs.tar.gz"
gzip -t "$work/rootfs.tar.gz"
ln -T -- "$work/rootfs.tar.gz" "$output"
sha256sum -- "$output"
