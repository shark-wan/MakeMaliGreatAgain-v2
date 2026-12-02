#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 3 || ( $1 != base && $1 != panel && $1 != kde-full ) || $EUID != 0 ]]; then
    printf 'Run as root: %s {base|panel|kde-full} INPUT_DIR OUTPUT_DIR\n' "${0##*/}" >&2
    exit 2
fi

profile=$1
inputs=$(realpath -e -- "$2")
output=$(realpath -- "$3")
project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
locks=$project/evidence/opd2407-droidspaces-import-20261130/packaging

base=mmga-kde-va6-debian13-arm64.tar.zst
apt=mmga-opd2407-apt-inputs.tar.zst
name=mmga-opd2407-debian13-kde-arm64
options=(--opd2407)
import_options=()
if [[ $profile != base ]]; then
    name+=-$profile
    options+=(--droidspaces-panel)
    import_options+=(--panel)
fi
if [[ $profile == kde-full ]]; then
    options+=(--kde-full)
fi

mkdir -p -- "$output"
if [[ -e $output/release || -L $output/release || -e $output/checks || -L $output/checks ]]; then
    printf 'Use a new output directory: %s\n' "$output" >&2
    exit 2
fi
work=$(mktemp -d -- "$output/.rootfs.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT

mkdir -- "$work/apt" "$work/release" "$output/checks"
checks=$output/checks
for file in "$base" "$apt"; do
    awk -v file="$file" '$2 == file { print; found=1 } END { exit !found }' \
        "$locks/rebuild-inputs.sha256"
done >"$checks/inputs.sha256"
(cd "$inputs" && sha256sum --check --strict "$checks/inputs.sha256")
base_sha=$(awk -v file="$base" '$2 == file { print $1 }' "$checks/inputs.sha256")
tar --zstd -xf "$inputs/$apt" -C "$work/apt"
(cd "$work/apt" && sha256sum --check --strict "$locks/debian-apt.sha256")

zstd_archive=$work/$name.tar.zst
"$project/scripts/add-rootfs-desktop-apps.sh" "${options[@]}" --apt-inputs "$work/apt" \
    "$inputs/$base" "$base_sha" "$zstd_archive"
rm -rf -- "$work/apt"

zstd_sha=$(sha256sum <"$zstd_archive")
archive=$work/release/$name.tar.gz
"$project/scripts/package-droidspaces-import.sh" "${import_options[@]}" "$zstd_archive" "$archive" "${zstd_sha%% *}"
rm -- "$zstd_archive"

(
    cd -- "$work/release"
    sha256sum -- "$name.tar.gz" >SHA256SUMS
    sha256sum --check --strict SHA256SUMS
)
import_sha=$(cut -d' ' -f1 "$work/release/SHA256SUMS")
install -m 0644 "$zstd_archive.packages" "$checks/desktop-apps.tsv"

export ROOTFS_UID=9000 REQUIRE_ANLAND_KOPPER=1 REQUIRE_OPENCL=1 REQUIRE_VAAPI=1
export EXPECTED_KWIN_SHA256=1696c40dbcf1291c8622e0686b4e7988274b534a37d50a062c53a4aacaa8ffdb
export EXPECTED_PANVK_SHA256=ca11608d5cb6afae68e70a21f9b77c934c88342fa92958fa3693aa073fdf5450
export EXPECTED_EGL_SHA256=deed6fc31ac9652027d34d7c8d09a4199f1746ca0873d020500dde4fab3b5a17
export EXPECTED_WAYLAND_SHA256=e0c81246f625ef57a78a277cba4ecf89e23c3285b32f00e9c8583e8bbd0d54af
export EXPECTED_CLVK_SHA256=a127e14f7b71d85872b3f1b1a71b435e44ee01e11077b7ee3699d1ba818138e9
export EXPECTED_PACKAGE_LAUNCHER_SHA256=b084e9dcf41fe86427ca2a427ab14e2c328e562cc78b4b8eb0f75843da6350be
VERIFY_OUT=$work/verify "$project/scripts/verify-rootfs.sh" "$archive" "$import_sha"

root=$work/verify/root
LC_ALL=C dpkg-query --admindir="$root/var/lib/dpkg" -W \
    -f='${Package}\t${Version}\t${Architecture}\t${Status}\n' |
    awk -F '\t' '$4 ~ /^(install|hold) ok installed$/' |
    LC_ALL=C sort >"$checks/installed-packages.tsv"
if [[ $profile == kde-full ]]; then
    "$project/scripts/verify-opd2407-kde-full.sh" "$root" "$checks/installed-packages.tsv" \
        >"$checks/kde-full.log"
else
    diff -u -- "$locks/installed-packages.tsv" "$checks/installed-packages.tsv"
fi
[[ $(stat -c '%a %u:%g' "$root/home/mmga") == '700 9000:9000' ]]
[[ $(readlink "$root/etc/systemd/system/multi-user.target.wants/mmga-opd2407-card0.service") == \
    /etc/systemd/system/mmga-opd2407-card0.service ]]
chroot "$root" /usr/bin/id -G mmga | tr ' ' '\n' | grep -Fx '1023'

if [[ $profile != base ]]; then
    service=mmga-droidspaces-desktop
    unit=etc/systemd/system/$service.service
    launcher=usr/local/sbin/$service
    plasma_launcher=usr/local/libexec/mmga-start-anland-plasma
    [[ $(stat -c '%a %u:%g' "$root/$unit") == '644 0:0' ]]
    [[ $(stat -c '%a %u:%g' "$root/$launcher") == '755 0:0' ]]
    [[ $(stat -c '%a %u:%g' "$root/$plasma_launcher") == '755 0:0' ]]
    [[ $(stat -c '%a %u:%g' "$root/container.config") == '644 0:0' ]]
    [[ $(readlink "$root/etc/systemd/system/multi-user.target.wants/$service.service") == /"$unit" ]]
    cmp -- "$project/rootfs/opd2407/$service.service" "$root/$unit"
    cmp -- "$project/rootfs/opd2407/$service" "$root/$launcher"
    cmp -- "$project/scripts/start-anland-plasma.sh" "$root/$plasma_launcher"
    cmp -- "$project/rootfs/opd2407/container.config" "$root/container.config"
    sh -n "$root/$launcher"
    (cd "$root" && sha256sum -- "$unit" "$launcher" "$plasma_launcher" container.config) >"$checks/panel.sha256"
fi

install -m 0644 "$work/verify/verify.log" "$checks/verify.log"
cp -- "$work/release/SHA256SUMS" "$checks/SHA256SUMS"
mv -T -- "$work/release" "$output/release"
