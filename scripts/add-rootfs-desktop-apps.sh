#!/usr/bin/env bash
set -euo pipefail

opd2407=0
apt_inputs=
droidspaces_panel=0
kde_full=0
while [[ ${1:-} == --* ]]; do
    case $1 in
        --opd2407)
            opd2407=1
            shift
            ;;
        --apt-inputs)
            [[ $# -ge 2 && -n $2 ]] || exit 2
            apt_inputs=$(realpath -e -- "$2")
            shift 2
            ;;
        --droidspaces-panel)
            droidspaces_panel=1
            shift
            ;;
        --kde-full)
            kde_full=1
            shift
            ;;
        *)
            break
            ;;
    esac
done
if [[ $# != 3 || ${3:-} != *.tar.zst ]] ||
   (( (droidspaces_panel && ! opd2407) || (kde_full && ! droidspaces_panel) )); then
    printf 'Usage: %s [--opd2407 [--droidspaces-panel [--kde-full]]] [--apt-inputs DIRECTORY] INPUT.tar.zst INPUT_SHA256 OUTPUT.tar.zst\n' "${0##*/}" >&2
    exit 2
fi

input=$1
expected=$2
output=$3
project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
[[ $EUID == 0 ]] || { printf 'Run as root on Debian with native or emulated ARM64.\n' >&2; exit 2; }
[[ $expected =~ ^[0-9a-f]{64}$ && -f $input ]] || exit 2
[[ ! -e $output && ! -L $output && ! -e $output.packages ]] || exit 2

input_hash=$(sha256sum <"$input")
[[ ${input_hash%% *} == "$expected" ]] || { printf 'Input SHA-256 mismatch.\n' >&2; exit 1; }

work=$(mktemp -d -- "$output.work.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
work=$(realpath -- "$work")
root=$work/root
mkdir -- "$root"
tar --zstd --numeric-owner --same-owner --acls --xattrs --xattrs-include='*' \
    --xattrs-exclude='security.selinux' -xf "$input" -C "$root"
grep -Fxq 'VERSION_ID="13"' "$root/etc/os-release"
[[ $(chroot "$root" /usr/bin/dpkg --print-architecture) == arm64 ]]

runtime_paths=(
    usr/bin/kwin_wayland
    usr/bin/Xwayland
    usr/lib/aarch64-linux-gnu/libkwin.so.6.3.6
    opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so
    opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libEGL_mesa.so.0
    opt/mmga/wayland-1.26.0/lib/libwayland-client.so.0.26.0
    usr/lib/aarch64-linux-gnu/mmga/libclvk.so
    usr/lib/aarch64-linux-gnu/mmga-vaapi/dri/libgallium_drv_video.so
    usr/lib/aarch64-linux-gnu/mmga-vaapi/libtva_drm_shim_wayland.so
    opt/mmga/bin/start-anland-plasma
)
(cd "$root" && sha256sum -- "${runtime_paths[@]}") >"$work/runtime.sha256"

cat >"$root/etc/apt/sources.list" <<'APT'
deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] https://deb.debian.org/debian trixie main
deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] https://deb.debian.org/debian trixie-updates main
deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] https://deb.debian.org/debian-security trixie-security main
APT

install_packages() {
    local archive_inputs=$1
    shift
    local installed local_apt= policy
    local -a network_isolation=()
    installed=$(dpkg-query --admindir="$root/var/lib/dpkg" -W -f='${Status}\n' "$@" 2>/dev/null || :)
    if [[ $installed == "$(printf 'install ok installed\n%.0s' "$@")" ]]; then
        return 0
    fi
    if [[ -n $archive_inputs ]]; then
        local_apt=$(mktemp -d -- "$root/var/tmp/mmga-apt.XXXXXXXX")
        chmod 0755 -- "$local_apt"
        cp -a -- "$archive_inputs/debian" "$archive_inputs/debian-security" "$local_apt/"
        local_apt=${local_apt#"$root"}
        cat >"$root$local_apt/sources.list" <<APT
deb [arch=arm64 check-valid-until=no signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] file:$local_apt/debian trixie main
deb [arch=arm64 check-valid-until=no signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] file:$local_apt/debian trixie-updates main
deb [arch=arm64 check-valid-until=no signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] file:$local_apt/debian-security trixie-security main
APT
        network_isolation=(unshare --net --)
    else
        mv -- "$root/etc/resolv.conf" "$work/resolv.conf"
        cp -L -- /etc/resolv.conf "$root/etc/resolv.conf"
    fi
    policy=$root/usr/sbin/policy-rc.d
    if [[ -e $policy || -L $policy ]]; then
        mv -- "$policy" "$work/policy-rc.d"
    fi
    printf '%s\n' '#!/bin/sh' 'exit 101' >"$policy"
    chmod 0755 -- "$policy"
    "${network_isolation[@]}" chroot "$root" /usr/bin/env \
        DEBIAN_FRONTEND=noninteractive LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin \
        /bin/bash -s -- "$local_apt" "$@" <<'DEBIAN'
set -euo pipefail
local_apt=$1
shift
apt=(apt-get -o Acquire::https::Timeout=25 -o Acquire::Retries=2)
if [[ -n $local_apt ]]; then
    mkdir -- "$local_apt/lists"
    apt+=(-o "Dir::Etc::sourcelist=$local_apt/sources.list" -o Dir::Etc::sourceparts=-
        -o "Dir::State::lists=$local_apt/lists" -o Acquire::Languages=none -o Dpkg::Use-Pty=0)
fi
"${apt[@]}" -o APT::Update::Error-Mode=any update
install_options=(--no-install-recommends --no-upgrade --no-remove)
plan=$("${apt[@]}" -s install "${install_options[@]}" "$@")
# These packages can have the same Debian version as our rebuilt packages.
# APT may select the stock build again to satisfy an exact dependency.
if grep -E '^Inst (kwin-common|kwin-data|kwin-wayland|libkwin6|xwayland)(:arm64)? ' <<<"$plan"; then
    echo 'APT plans to replace an MMGA Anland package.' >&2
    exit 1
fi
"${apt[@]}" install -y "${install_options[@]}" "$@"
"${apt[@]}" clean
DEBIAN

    if [[ -n $local_apt ]]; then
        rm -rf -- "$root$local_apt"
    else
        mv -fT -- "$work/resolv.conf" "$root/etc/resolv.conf"
    fi
    rm -- "$policy"
    if [[ -e $work/policy-rc.d || -L $work/policy-rc.d ]]; then
        mv -- "$work/policy-rc.d" "$policy"
    fi
}

applications=(chromium chromium-sandbox firefox-esr firefox-esr-l10n-zh-cn curl ffmpeg mpv systemsettings)
install_packages "$apt_inputs" "${applications[@]}"
if (( kde_full )); then
    mapfile -t kde_packages <"$project/rootfs/opd2407/kde-full-packages.list"
    # The locked browser archive contains only the original profile's packages.
    install_packages "" "${kde_packages[@]}"
    applications+=("${kde_packages[@]}")
fi

audit=$(chroot "$root" /usr/bin/dpkg --audit)
if [[ -n $audit ]]; then
    printf '%s\n' "$audit" >&2
    exit 1
fi

if (( opd2407 )); then
    chroot "$root" /bin/bash -s <<'DEBIAN'
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
# On OPD2407 the Android network policy rejects traffic from the original
# synthetic UID 62000. Reserve an unassigned UID below the Android app range.
test "$(id -u mmga):$(id -g mmga)" = 62000:62000
! getent passwd 9000
! getent group 9000
groupmod -g 9000 mmga
usermod -u 9000 -g 9000 mmga
find / -xdev -uid 62000 -exec chown -h 9000 {} +
find / -xdev -gid 62000 -exec chgrp -h 9000 {} +
test "$(stat -c '%u:%g' /home/mmga)" = 9000:9000
# The optional bind covers one Android Download subdirectory.
groupadd -g 1023 android-media-rw
usermod -aG android-media-rw mmga
DEBIAN
    install -Dm0755 "$project/rootfs/opd2407/mmga-opd2407-card0" \
        "$root/usr/local/sbin/mmga-opd2407-card0"
    install -Dm0644 "$project/rootfs/opd2407/mmga-opd2407-card0.service" \
        "$root/etc/systemd/system/mmga-opd2407-card0.service"
    systemctl --root="$root" enable mmga-opd2407-card0.service
fi

if (( droidspaces_panel )); then
    "$project/scripts/install-droidspaces-panel.sh" "$root"
fi
if (( kde_full )); then
    "$project/scripts/configure-rootfs-kde-full.sh" "$root"
    "$project/scripts/configure-rootfs-mali-only.sh" "$root"
    "$project/scripts/stage-opd2407-usb-manager.sh" "$root"
fi

find "$root/var/lib/apt/lists" -maxdepth 1 -type f -delete
if [[ -f $root/etc/machine-id ]]; then
    truncate -s 0 -- "$root/etc/machine-id"
fi
rm -f -- "$root/var/lib/dbus/machine-id"

(cd "$root" && sha256sum -c "$work/runtime.sha256")
dpkg-query --admindir="$root/var/lib/dpkg" -W -f='${Package}\t${Version}\t${Architecture}\t${Status}\n' \
    "${applications[@]}" >"$work/packages"
tar --numeric-owner --acls --xattrs --xattrs-include='*' \
    --xattrs-exclude='security.selinux' -C "$root" -I 'zstd -T2' -cf "$work/rootfs.tar.zst" .
zstd -t -- "$work/rootfs.tar.zst"
ln -T -- "$work/rootfs.tar.zst" "$output"
if ! ln -T -- "$work/packages" "$output.packages"; then
    rm -- "$output"
    exit 1
fi
sha256sum -- "$output"
