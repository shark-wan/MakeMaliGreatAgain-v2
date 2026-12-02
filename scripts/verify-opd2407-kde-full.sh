#!/usr/bin/env bash
set -euo pipefail

[[ $# == 2 ]] || {
    printf 'Usage: %s EXTRACTED_ROOTFS INSTALLED_PACKAGES_TSV\n' "${0##*/}" >&2
    exit 2
}
root=$1
installed=$2
project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
profile=$project/rootfs/opd2407/kde-full

missing=$(LC_ALL=C comm -23 \
    "$project/rootfs/opd2407/kde-full-packages.list" \
    <(cut -f1 -- "$installed" | LC_ALL=C sort -u))
if [[ -n $missing ]]; then
    printf 'Missing KDE profile packages:\n%s\n' "$missing" >&2
    exit 1
fi

(
    cd -- "$root"
    sha256sum --check --strict <<'CORE'
f14ade69bdb5d39ef3764b728bde40fa1a648db371ae3258ebca517d9da8e30e  usr/lib/aarch64-linux-gnu/libkwin.so.6.3.6
b861f87af7826860e0c70bb1800c83fd6383f15561b2fb67f50771c06dfe6fc3  usr/bin/Xwayland
CORE
)

for binary in kscreen-doctor fcitx5 pipewire pipewire-pulse wireplumber; do
    [[ -x $root/usr/bin/$binary ]] || { printf 'Missing %s\n' "$binary" >&2; exit 1; }
done
cmp -- "$profile/plasma-environment.sh" "$root/etc/xdg/plasma-workspace/env/mmga-kde-full.sh"
cmp -- "$profile/90-mmga-portal-rt-workaround.conf" \
    "$root/etc/pipewire/client.conf.d/90-mmga-portal-rt-workaround.conf"
cmp -- "$profile/portal-desktop.service" \
    "$root/usr/local/share/dbus-1/services/org.freedesktop.portal.Desktop.service"
cmp -- "$profile/start-desktop-portal" "$root/usr/local/libexec/mmga-start-desktop-portal"
[[ $(stat -c '%a %u:%g' "$root/usr/local/libexec/mmga-start-desktop-portal") == '755 0:0' ]]
cmp -- "$profile/desktop-session-bus.conf" "$root/etc/mmga/desktop-session-bus.conf"
cmp -- "$profile/mmga-desktop-documents.service" "$root/etc/systemd/system/mmga-desktop-documents.service"
cmp -- "$profile/40-document-portal.conf" \
    "$root/etc/systemd/system/mmga-droidspaces-desktop.service.d/40-document-portal.conf"
cmp -- "$profile/mmga-networkd-generator" "$root/usr/lib/systemd/system-generators/mmga-networkd-generator"
[[ -x $root/usr/lib/systemd/system-generators/mmga-networkd-generator ]]
cmp -- "$profile/chromium-anland" "$root/etc/chromium.d/mmga-anland"
[[ $(stat -c '%a %u:%g' "$root/etc/chromium.d/mmga-anland") == '644 0:0' ]]
sh -n "$root/etc/chromium.d/mmga-anland"
cmp -- "$profile/fcitx-profile" "$root/home/mmga/.config/fcitx5/profile"

chroot "$root" /usr/bin/setpriv --reuid=mmga --regid=mmga --init-groups --no-new-privs \
    /bin/sh -ec '
        probe=$(mktemp /home/mmga/.config/mmga-kconfig.XXXXXXXX)
        trap "rm -f -- \"\$probe\"" EXIT
        kwriteconfig6 --file "$probe" --group Daemon --key Autolock --type bool false
        test "$(kreadconfig6 --file "$probe" --group Daemon --key Autolock)" = false
    '

chroot "$root" /usr/bin/env LC_ALL=C /usr/bin/locale -a |
    awk '/^en_US\.utf8$/ { en=1 } /^zh_CN\.utf8$/ { zh=1 } END { exit !(en && zh) }'
chroot "$root" /bin/sh -c '. /etc/locale.conf && [ "$LANG" = zh_CN.UTF-8 ]'
if compgen -G "$root/etc/ssh/ssh_host_*_key" >/dev/null ||
    find "$root/etc/systemd/system" -type l \( -name ssh.service -o -name ssh.socket \) -print |
    grep -q .; then
    printf 'SSH must be opt-in with per-container host keys\n' >&2
    exit 1
fi

qualcomm=$(find "$root/usr" "$root/etc" "$root/opt" \
    \( -iname freedreno_icd\*.json -o -iname libvulkan_freedreno.so\* -o -iname \*turnip\* \
       -o -name kgsl_dri.so -o -name msm_dri.so -o -name droidspaces-gbm \) -print)
if [[ -n $qualcomm || -d $root/opt/google/chrome ]]; then
    printf 'Unexpected Qualcomm or Gold Chrome assets:\n%s\n' "$qualcomm" >&2
    exit 1
fi
for config in "$root"/etc/environment "$root"/etc/environment.d/*.conf \
    "$root"/etc/mmga/*.env "$root"/etc/profile.d/*.sh; do
    if [[ -f $config ]] && grep -nE \
        '^[[:blank:]]*(export[[:blank:]]+)?(MESA_LOADER_DRIVER_OVERRIDE="?msm|GALLIUM_DRIVER="?kgsl|FD_FORCE_KGSL="?(1|true))\b' \
        "$config"; then
        printf 'Unexpected Qualcomm driver setting in %s\n' "${config#"$root"}" >&2
        exit 1
    fi
done

chroot "$root" /usr/bin/env QT_QPA_PLATFORM=offscreen /usr/local/bin/mmga-usb-manager --self-test
printf 'list\n' | chroot "$root" /usr/libexec/mmga-usb-manager-backend

printf '%s\n' 'KDE full profile packages, locale, SSH defaults, and Mali-only graphics paths verified.'
