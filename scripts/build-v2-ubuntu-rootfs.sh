#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
profile=$project/rootfs/ubuntu2604
udev_dropin=etc/systemd/system/systemd-udev-trigger.service.d/10-droidspaces.conf
image=ubuntu-26.04-server-cloudimg-arm64-root.tar.xz
cloud_keyring=${UBUNTU_CLOUD_KEYRING:-/usr/share/keyrings/ubuntu-cloudimage-keyring.gpg}

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
usage() {
    printf 'Usage: %s {--developer-base INPUT_DIR OUTPUT_DIR|{--developer-runtime|--release} INPUT_DIR RUNTIME_DEBS OUTPUT_DIR}\n' "${0##*/}" >&2
    printf 'Set MMGA_APT_ARCHIVES to reuse .deb downloads from a local APT archive directory.\n' >&2
    printf 'Set MMGA_DEVELOPER_BASE to reuse the output directory from --developer-base.\n' >&2
    exit 2
}

mode=${1:-}
case $mode in
    --developer-base)
        [[ $# == 3 ]] || usage
        runtime=
        name=mmga-ubuntu2604-gold-kde-arm64-developer-base
        ;;
    --developer-runtime|--release)
        [[ $# == 4 ]] || usage
        runtime=$(realpath -e -- "$3")
        name=mmga-ubuntu2604-gold-kde-arm64
        case $mode in
            --developer-runtime) name+=-developer-runtime ;;
        esac
        ;;
    *) usage ;;
esac

[[ $EUID == 0 ]] || die 'Run the builder as root on a build host with ARM64 execution support'
if [[ $(uname -m) != aarch64 ]]; then
    grep -qx enabled /proc/sys/fs/binfmt_misc/qemu-aarch64 || die 'Enable the QEMU ARM64 binfmt interpreter'
fi
input=$(realpath -e -- "$2")
output=$(realpath -m -- "${!#}")
[[ -r $cloud_keyring ]] || die 'Install the Ubuntu cloud image signing keyring'
[[ ! -e $output && ! -L $output ]] || die "Use a new output directory: $output"
work=$(mktemp -d -- "$(dirname -- "$output")/.ubuntu2604.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
install -d -- "$work/root" "$work/result"
root=$work/root
result=$work/result
gpgv --keyring "$cloud_keyring" "$input/SHA256SUMS.gpg" "$input/SHA256SUMS"
awk -v image="$image" '$2 == "*" image { print; matches++ } END { exit (matches != 1) }' \
    "$input/SHA256SUMS" >"$result/base.sha256"
(cd -- "$input" && sha256sum --strict --check "$result/base.sha256")
cp -- "$input/SHA256SUMS" "$input/SHA256SUMS.gpg" "$result/"

archive_xattrs=(--xattrs --xattrs-include='user.*' --xattrs-include=security.capability --acls)
# Droidspaces mounts /dev at boot. Build-time nodes live in an isolated tmpfs.
reuse_base=0
if [[ -n ${MMGA_DEVELOPER_BASE:-} ]]; then
    [[ $mode != --developer-base ]] || die 'Developer-base reuse requires a runtime or release build'
    base=$(realpath -e -- "$MMGA_DEVELOPER_BASE")
    base_name=mmga-ubuntu2604-gold-kde-arm64-developer-base.tar.gz
    cmp -s -- "$base/base.sha256" "$result/base.sha256" ||
        die 'Developer base was built from a different Ubuntu image'
    awk -v file="$base_name" '
        $2 == file && length($1) == 64 && $1 !~ /[^0-9a-f]/ { print $1 "  " $2; matches++ }
        END { exit (matches != 1) }
    ' "$base/SHA256SUMS" >"$result/developer-base.sha256"
    (cd -- "$base" && sha256sum --strict --check "$result/developer-base.sha256")
    tar --extract --gzip --file "$base/$base_name" --directory "$root" --numeric-owner \
        --same-permissions "${archive_xattrs[@]}" --anchored --exclude=container.config
    reuse_base=1
else
    tar --extract --xz --file "$input/$image" --directory "$root" --numeric-owner --same-permissions \
        "${archive_xattrs[@]}" --exclude=dev --exclude='./dev' --exclude=proc --exclude='./proc' \
        --exclude=sys --exclude='./sys'
fi
install -d -- "$root/dev" "$root/proc" "$root/sys"
rm -f -- "$root/etc/resolv.conf" "$root/etc/.resolv.conf.systemd-resolved.bak" \
    "$root/etc/apt/sources.list"
install -m 0644 /etc/resolv.conf "$root/etc/resolv.conf"
find "$root/etc/apt/sources.list.d" -mindepth 1 -maxdepth 1 -type f -delete
install -Dm0644 "$profile/ubuntu.sources" "$root/etc/apt/sources.list.d/ubuntu.sources"
install -Dm0644 "$profile/no-snap-or-gnome.pref" "$root/etc/apt/preferences.d/mmga-container"
install -Dm0644 "$profile/systemd-udev-trigger-droidspaces.conf" "$root/$udev_dropin"

if [[ -n ${MMGA_APT_ARCHIVES:-} ]]; then
    apt_archives=$(realpath -e -- "$MMGA_APT_ARCHIVES")
    [[ -d $apt_archives ]] || die "Expected an APT archive directory: $apt_archives"
    install -d -- "$root/var/cache/apt/archives"
    find "$apt_archives" -maxdepth 1 -type f -name '*.deb' \
        -exec cp --reflink=auto -t "$root/var/cache/apt/archives" -- {} +
fi

source "$profile/firefox-apt.sh"
stage_firefox_apt "$root"

install -d -- "$root/tmp/mmga-build/debs"
if [[ -n $runtime ]]; then
    shopt -s nullglob
    packages=("$runtime"/*.deb)
    (( ${#packages[@]} )) || die "No .deb packages in $runtime"
    for package in "${packages[@]}"; do
        [[ $(dpkg-deb -f "$package" Architecture) =~ ^(arm64|all)$ ]] || die "Unexpected package architecture: $package"
        install -m 0644 -- "$package" "$root/tmp/mmga-build/debs/"
    done
    (cd -- "$runtime" && sha256sum -- ./*.deb) >"$result/gpu-debs.sha256"
    install -Dm0755 "$profile/mmga-droidspaces-desktop" "$root/usr/local/sbin/mmga-droidspaces-desktop"
    install -Dm0644 "$profile/mmga-droidspaces-desktop.service" \
        "$root/etc/systemd/system/mmga-droidspaces-desktop.service"
    install -Dm0644 "$profile/kscreenlockerrc" "$root/etc/xdg/kscreenlockerrc"
    install -Dm0644 "$profile/powerdevilrc" "$root/etc/xdg/powerdevilrc"
    install -Dm0644 "$profile/org.bluez.obex.service" \
        "$root/usr/local/share/dbus-1/services/org.bluez.obex.service"
    install -m 0644 "$profile/anland.pref" "$root/tmp/mmga-build/anland.pref"
fi

install -m 0755 "$profile/configure.sh" "$root/tmp/mmga-build/configure"
install -m 0755 "$profile/install-gold-kde.sh" "$root/tmp/mmga-build/install-gold-kde"
install -m 0755 "$profile/configure-desktop.sh" "$root/tmp/mmga-build/configure-desktop"
install -d "$root/tmp/mmga-build/kde-defaults"
kde_defaults=$project/rootfs/opd2407/kde-full
install -m 0644 "$kde_defaults"/{fcitx-profile,fcitx-xwayland.desktop,fcitx-xwayland.sh,plasma-localerc} \
    "$root/tmp/mmga-build/kde-defaults/"
install -Dm0644 "$profile/plasma-localization.sh" \
    "$root/etc/xdg/plasma-workspace/env/10-mmga-localization.sh"
install -Dm0644 "$profile/desktop-browser.list" "$root/etc/xdg/mimeapps.list"
install -Dm0644 "$profile/firefox-policies.json" "$root/etc/firefox/policies/policies.json"

unshare --mount --pid --fork --propagation private /bin/bash -s -- "$root" "$mode" "$reuse_base" <<'ISOLATED'
set -euo pipefail
mount -t proc proc "$1/proc"
mount -t tmpfs -o mode=0755,nosuid tmpfs "$1/dev"
install -d "$1/dev/pts"
mount -t devpts -o newinstance,nosuid,noexec,ptmxmode=0666,mode=0620,gid=5 devpts "$1/dev/pts"
ln -s pts/ptmx "$1/dev/ptmx"
for node in null zero random urandom tty; do
    read -r major minor < <(stat -c '%t %T' "/dev/$node")
    mknod -m 0666 "$1/dev/$node" c "$((16#$major))" "$((16#$minor))"
done
ln -s /proc/self/fd "$1/dev/fd"
ln -s fd/0 "$1/dev/stdin"
ln -s fd/1 "$1/dev/stdout"
ln -s fd/2 "$1/dev/stderr"
chroot "$1" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C \
    DEBIAN_FRONTEND=noninteractive /tmp/mmga-build/configure "$2" "$3"
ISOLATED

rm -rf -- "$root/tmp/mmga-build"
cmp -s -- "$profile/systemd-udev-trigger-droidspaces.conf" "$root/$udev_dropin" ||
    die 'The installed udev coldplug condition differs from the Droidspaces profile'
printf 'nameserver 8.8.8.8\n' >"$root/etc/resolv.conf"
cp -- "$profile/container.config" "$result/container.config"
[[ $(stat -c '%s' "$result/container.config") -le 512 ]] || die 'Droidspaces preset exceeds one tar record'
dpkg-query --admindir="$root/var/lib/dpkg" -W -f='${Package}\t${Version}\t${Architecture}\t${Status}\n' |
    awk -F '\t' '$4 ~ /^(install|hold) ok installed$/' |
    LC_ALL=C sort >"$result/installed-packages.tsv"

# The Droidspaces import picker reads the preset from the start of the gzip stream.
tar --format=ustar --owner=0 --group=0 --mode=0644 --mtime=@0 \
    -cf "$work/preset.tar" -C "$result" container.config
{
    dd if="$work/preset.tar" bs=512 count=2 status=none
    tar --numeric-owner --xattrs --acls -cf - -C "$root" .
} | gzip -n -1 >"$result/$name.tar.gz"
tar -tf "$result/$name.tar.gz" | awk -v udev="./$udev_dropin" '
    NR == 1 && $0 != "container.config" { invalid=1 }
    /^(\.\/)*container\.config\/?$/ { presets++ }
    $0 == udev { udev_dropins++ }
    END { exit (invalid || presets != 1 || udev_dropins != 1) }
' || die 'Expected container.config as the first tar member and one Droidspaces udev coldplug drop-in'
(cd -- "$result" && sha256sum -- "$name.tar.gz" >SHA256SUMS)
mv -T -- "$result" "$output"
printf 'Ubuntu 26.04 ARM64 rootfs: %s/%s.tar.gz\n' "$output" "$name"
