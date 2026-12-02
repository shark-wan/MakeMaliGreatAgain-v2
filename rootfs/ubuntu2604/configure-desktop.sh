#!/usr/bin/env bash
set -euo pipefail

defaults=$1
home=$(getent passwd MMGA | cut -d: -f6)
uid=$(id -u MMGA)
gid=$(id -g MMGA)

# Generate the locales before setting the defaults for Plasma and login shells.
sed -i -E 's/^#[[:space:]]*(en_US|zh_CN)\.UTF-8 UTF-8$/\1.UTF-8 UTF-8/' /etc/locale.gen
LC_ALL=C locale-gen
LC_ALL=C update-locale --reset LANG=zh_CN.UTF-8 LANGUAGE=zh_CN:en_US
locale -a | awk '/^en_US\.utf8$/ { en=1 } /^zh_CN\.utf8$/ { zh=1 } END { exit !(en && zh) }'

install -Dm0644 "$defaults/plasma-localerc" /etc/xdg/plasma-localerc
install -Dm0644 "$defaults/fcitx-xwayland.desktop" /etc/xdg/autostart/mmga-fcitx-xwayland.desktop
install -Dm0755 "$defaults/fcitx-xwayland.sh" /usr/local/libexec/mmga-fcitx-xwayland
install -d -m 0700 -o "$uid" -g "$gid" -- "$home/.config" "$home/.config/fcitx5"
install -m 0600 -o "$uid" -g "$gid" -- "$defaults/fcitx-profile" "$home/.config/fcitx5/profile"

as_desktop_user=(setpriv --reuid="$uid" --regid="$gid" --init-groups -- env HOME="$home" LC_ALL=C.UTF-8)
test -r /usr/share/applications/org.fcitx.Fcitx5.desktop
"${as_desktop_user[@]}" kwriteconfig6 --file "$home/.config/kwinrc" \
    --group Wayland --key InputMethod /usr/share/applications/org.fcitx.Fcitx5.desktop
"${as_desktop_user[@]}" kwriteconfig6 --file "$home/.config/kwinrc" \
    --group Wayland --key VirtualKeyboardEnabled --type bool true

# The automatic container session does not collect a password for pam_kwallet.
"${as_desktop_user[@]}" kwriteconfig6 --file "$home/.config/kwalletrc" \
    --group Wallet --key Enabled --type bool false
