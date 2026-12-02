#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 1 || $EUID != 0 ]]; then
    printf 'Usage as root: %s ROOTFS\n' "${0##*/}" >&2
    exit 2
fi

root=$(realpath -e -- "$1")
project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
files=$project/rootfs/opd2407/kde-full
[[ $root != / && -x $root/usr/bin/pipewire && -x $root/usr/bin/fcitx5 ]]

sed -i -E 's/^# (en_US|zh_CN)\.UTF-8 UTF-8$/\1.UTF-8 UTF-8/' "$root/etc/locale.gen"
chroot "$root" /usr/bin/env LC_ALL=C /usr/sbin/locale-gen
chroot "$root" /usr/bin/env LC_ALL=C /usr/sbin/update-locale --reset LANG=zh_CN.UTF-8
ln -sfn -- /usr/share/zoneinfo/Asia/Shanghai "$root/etc/localtime"
printf '%s\n' Asia/Shanghai >"$root/etc/timezone"

install -Dm0644 "$files/plasma-localerc" "$root/etc/xdg/plasma-localerc"
install -Dm0644 "$files/plasma-environment.sh" "$root/etc/xdg/plasma-workspace/env/mmga-kde-full.sh"
install -Dm0644 "$files/90-mmga-portal-rt-workaround.conf" \
    "$root/etc/pipewire/client.conf.d/90-mmga-portal-rt-workaround.conf"
install -Dm0644 "$files/portal-desktop.service" \
    "$root/usr/local/share/dbus-1/services/org.freedesktop.portal.Desktop.service"
install -Dm0755 "$files/start-desktop-portal" "$root/usr/local/libexec/mmga-start-desktop-portal"
install -Dm0644 "$files/desktop-session-bus.conf" "$root/etc/mmga/desktop-session-bus.conf"
install -Dm0644 "$files/mmga-desktop-documents.service" \
    "$root/etc/systemd/system/mmga-desktop-documents.service"
install -Dm0644 "$files/40-document-portal.conf" \
    "$root/etc/systemd/system/mmga-droidspaces-desktop.service.d/40-document-portal.conf"
install -Dm0755 "$files/mmga-networkd-generator" \
    "$root/usr/lib/systemd/system-generators/mmga-networkd-generator"
install -Dm0644 "$files/chromium-anland" "$root/etc/chromium.d/mmga-anland"
install -Dm0644 "$files/fcitx-xwayland.desktop" "$root/etc/xdg/autostart/mmga-fcitx-xwayland.desktop"
install -Dm0755 "$files/fcitx-xwayland.sh" "$root/usr/local/libexec/mmga-fcitx-xwayland"

home=$root/home/mmga
uid=$(chroot "$root" /usr/bin/id -u mmga)
gid=$(chroot "$root" /usr/bin/id -g mmga)
install -d -m 0700 -o "$uid" -g "$gid" -- "$home/.config" "$home/.config/fcitx5"
install -m 0600 -o "$uid" -g "$gid" -- "$files/fcitx-profile" "$home/.config/fcitx5/profile"

# Merge Wayland input-method defaults with the base archive's KWin settings.
chroot --userspec="$uid:$gid" "$root" /usr/bin/kwriteconfig6 --file /home/mmga/.config/kwinrc \
    --group Wayland --key InputMethod /usr/share/applications/org.fcitx.Fcitx5.desktop
chroot --userspec="$uid:$gid" "$root" /usr/bin/kwriteconfig6 --file /home/mmga/.config/kwinrc \
    --group Wayland --key VirtualKeyboardEnabled --type bool true

# The host-network profile must start without an SSH listener or cloned keys.
systemctl --root="$root" disable ssh.service ssh.socket
rm -f -- "$root"/etc/ssh/ssh_host_*_key{,.pub}
install -Dm0644 "$files/ssh-keygen.conf" "$root/etc/systemd/system/ssh.service.d/mmga-keygen.conf"
install -Dm0644 "$files/ssh-keygen.conf" "$root/etc/systemd/system/ssh.socket.d/mmga-keygen.conf"
install -Dm0644 "$files/mmga-ssh-keygen.service" "$root/etc/systemd/system/mmga-ssh-keygen.service"
install -Dm0644 "$files/sshd-keys-only.conf" "$root/etc/ssh/sshd_config.d/00-mmga-keys-only.conf"

install -Dm0644 "$files/NOTICE" "$root/usr/share/doc/mmga-kde-full/GOLD-NOTICE"
install -Dm0644 "$files/LICENSE-Goldzxcbug" "$root/usr/share/doc/mmga-kde-full/LICENSE-Goldzxcbug"
