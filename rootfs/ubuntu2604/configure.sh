#!/usr/bin/env bash
set -euo pipefail

mode=$1
reuse_base=$2
[[ $(dpkg --print-architecture) == arm64 ]]
source /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 26.04 ]]
install -d /etc/cloud
touch /etc/cloud/cloud-init.disabled
printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d
chmod 0755 /usr/sbin/policy-rc.d
trap 'rm -f /usr/sbin/policy-rc.d' EXIT

assert_installed() {
    local package=$1 status
    status=$(dpkg-query -W -f='${db:Status-Status}' -- "$package")
    [[ $status == installed ]] || { printf 'Missing installed package: %s\n' "$package" >&2; exit 1; }
}

unwanted_packages() {
    dpkg-query -W -f='${Package}\t${db:Status-Status}\n' | awk -F '\t' '
        $2 == "installed" && $1 ~ /^(snapd|snap-confine|ubuntu-core-launcher|plasma-discover-backend-snap|fwupd-snap|gnome-shell|gnome-session|gnome-control-center|gnome-initial-setup|gdm3|ubuntu-session|vanilla-gnome-desktop|ubuntu-desktop|gnome-software|xdg-desktop-portal-gnome)$/ { print $1 }
        $2 == "installed" && $1 ~ /^(gnome-shell|gnome-session|gnome-control-center|ubuntu-desktop|gnome-software)-/ { print $1 }
    '
}

apt-get -o Acquire::Retries=3 -o APT::Update::Error-Mode=any update
mapfile -t unwanted < <(unwanted_packages)
if (( ${#unwanted[@]} )); then
    apt-get purge -y "${unwanted[@]}"
fi
/tmp/mmga-build/install-gold-kde
apt-get install -y --no-install-recommends \
    adb ca-certificates clinfo curl ffmpeg glmark2-wayland libvulkan1 mesa-utils mpv \
    ocl-icd-libopencl1 sudo vainfo vulkan-tools x11-utils
apt-get install -y --no-install-recommends firefox firefox-l10n-zh-cn
update-alternatives --set x-www-browser /usr/bin/firefox

if [[ $mode != --developer-base ]]; then
    apt-get install -y /tmp/mmga-build/debs/*.deb
    for package in kwin-common kwin-data kwin-wayland libkwin6 xwayland \
        mmga-mesa-wayland mmga-clvk mmga-vaapi mmga-v2-runtime-checks; do
        assert_installed "$package"
    done
    for package in kwin-common kwin-data kwin-wayland libkwin6 xwayland; do
        [[ $(dpkg-query -W -f='${Version}' "$package") == *+mmga* ]] || {
            printf 'Expected the MMGA Anland package: %s\n' "$package" >&2
            exit 1
        }
    done
    install -Dm0644 /tmp/mmga-build/anland.pref /etc/apt/preferences.d/mmga-anland
    [[ $(dpkg-query -W -f='${Version}' mmga-mesa-wayland) =~ ^27\. ]] || {
        printf 'The v2 runtime requires a Mesa 27 package.\n' >&2
        exit 1
    }
    grep -aq 'ANLAND_SOCKET' /usr/bin/kwin_wayland || {
        printf 'The Ubuntu KWin package must include the Anland backend.\n' >&2
        exit 1
    }
    grep -aq 'XWAYLAND_GBM_DEVICE' /usr/bin/Xwayland || {
        printf 'The Ubuntu Xwayland package must include the Anland GBM device patch.\n' >&2
        exit 1
    }
    test -r /etc/mmga/graphics.env
    test -r /etc/OpenCL/vendors/mmga-clvk.icd
    test -x /usr/libexec/mmga/opencl-vector-add
    sha256sum -c /usr/share/doc/mmga-clvk/vendor.sha256
    sha256sum -c /usr/share/doc/mmga-vaapi/runtime.sha256
    install -d -m 0755 /etc/mmga
    printf '2\n' >/etc/mmga/vaapi-bridge-version
    systemctl --root=/ enable mmga-droidspaces-desktop.service
fi

if [[ $reuse_base == 0 ]]; then
    groupadd --gid 9000 MMGA
    useradd --badname --create-home --uid 9000 --gid MMGA --shell /bin/bash --comment 'MMGA Desktop' MMGA
    printf 'MMGA:123\n' | chpasswd
fi
[[ $(id -u MMGA) == 9000 && $(id -gn MMGA) == MMGA && $(id -g MMGA) == 9000 ]]
usermod -aG sudo,video,render,audio MMGA
/tmp/mmga-build/configure-desktop /tmp/mmga-build/kde-defaults
for binding in droidspaces-gpu:786 android-media-rw:1023; do
    if ! getent group "${binding#*:}" >/dev/null; then
        groupadd --system -g "${binding#*:}" "${binding%:*}"
    fi
    group=$(getent group "${binding#*:}")
    usermod -aG "${group%%:*}" MMGA
done
id -Gn MMGA | tr ' ' '\n' | grep -Fx sudo
install -d -m 0755 /mnt/mmga-share
assert_installed kde-plasma-desktop
assert_installed sudo
assert_installed firefox
assert_installed xdg-utils
test -x /usr/lib/firefox/firefox
test -x /usr/bin/xdg-mime
[[ -z $(unwanted_packages) ]]
[[ -z $(dpkg --audit) ]]
apt-get check

# The guest shares Android's network namespace. Anland supplies the display.
printf '# Droidspaces supplies the container mounts.\n' >/etc/fstab
systemctl --root=/ set-default multi-user.target
systemctl --root=/ mask --force \
    display-manager.service sddm.service NetworkManager.service NetworkManager-dispatcher.service \
    systemd-networkd.service systemd-networkd.socket systemd-resolved.service \
    netplan-wpa@.service wpa_supplicant.service ssh.service ssh.socket
rm -f /etc/ssh/ssh_host_*_key /etc/ssh/ssh_host_*_key.pub
# ssl-cert.service generates the keypair in each imported container.
find /etc/ssl/certs -maxdepth 1 -type l \
    \( -lname ssl-cert-snakeoil.pem -o -lname '*/ssl-cert-snakeoil.pem' \) -delete
rm -f /etc/ssl/private/ssl-cert-snakeoil.key /etc/ssl/certs/ssl-cert-snakeoil.pem
rm -rf /snap /var/lib/snapd /var/cache/snapd
rm -f /var/lib/dbus/machine-id
truncate -s 0 /etc/machine-id
apt-get clean
