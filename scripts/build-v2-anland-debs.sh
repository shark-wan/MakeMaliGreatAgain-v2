#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
anland_commit=715e8e08c246d0f1808a39c3d2d27e53d9ea8a30
kwin_version=4:6.6.7-0ubuntu0.1
xwayland_version=2:24.1.10-1
kwin_dsc=kwin_${kwin_version#*:}.dsc
xwayland_dsc=xwayland_${xwayland_version#*:}.dsc
package_revision=+mmga1
jobs=${JOBS:-$(nproc)}

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
if [[ $# != 3 || ( $1 != --prepare && $1 != --build ) ]]; then
    printf 'Usage: %s {--prepare|--build} ANLAND_REPOSITORY OUTPUT_DIR\n' "${0##*/}" >&2
    exit 2
fi
source /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 26.04 ]] || die 'Run with Ubuntu 26.04 APT and build dependencies'
[[ $jobs =~ ^[1-9][0-9]*$ ]] || die 'JOBS must be a positive integer'
mode=$1
reference=$(realpath -e -- "$2")
out=$(realpath -m -- "$3")
arch=$(dpkg --print-architecture)
[[ $arch == arm64 || $mode == --prepare ]] || die 'Run binary packaging in an ARM64 Ubuntu 26.04 environment'
git -C "$reference" cat-file -e "$anland_commit^{commit}" 2>/dev/null || die "Missing Anland commit $anland_commit"
mkdir -- "$out"
cd -- "$out"
install -d overlay sources debs
(
    cd sources
    apt-get source --download-only "kwin=$kwin_version" "xwayland=$xwayland_version"
    sha256sum --strict --check "$project/rootfs/ubuntu2604/anland-sources.sha256"
)
git -C "$reference" archive "$anland_commit" -- consumers producers/kde libdisplay_producer common |
    tar -xf - -C overlay
overlay=$out/overlay/producers/kde/ubuntu2604_v5

# The source archive hashes above pin the files obtained from signed APT metadata.
dpkg-source --no-check -x "sources/$kwin_dsc" "$out/kwin"
dpkg-source --no-check -x "sources/$xwayland_dsc" "$out/xwayland"
cp -aL "$overlay/kwin/." kwin/
patch --batch --forward --fuzz=0 -p1 -d kwin -i "$overlay/kwin.patch"
patch --batch --forward --fuzz=0 -p1 -d kwin -i "$project/patches/anland/0002-kwin-transition-diagnostics.patch"
patch --batch --forward --fuzz=0 -p1 -d xwayland -i "$overlay/xwayland.patch"
printf 'Anland %s\nKWin %s\nXwayland %s\n' "$anland_commit" "$kwin_version" "$xwayland_version" >sources.tsv
[[ $mode == --build ]] || exit 0

add_package_revision() {
    local source=$1 version=$2 changelog=$1/debian/changelog timestamp
    timestamp=$(dpkg-parsechangelog --file="$changelog" --show-field Date)
    {
        printf '%s (%s%s) resolute; urgency=medium\n\n' "$source" "$version" "$package_revision"
        printf '  * Build the Anland v5.24 display transport for MMGA.\n\n'
        printf ' -- MakeMaliGreatAgain <build@mmga.invalid>  %s\n\n' "$timestamp"
        cat -- "$changelog"
    } >"$changelog.mmga"
    mv -- "$changelog.mmga" "$changelog"
}

add_package_revision kwin "$kwin_version"
add_package_revision xwayland "$xwayland_version"
for source in xwayland kwin; do
    (
        cd -- "$source"
        dpkg-checkbuilddeps
        DEB_BUILD_OPTIONS="nocheck noautodbgsym parallel=$jobs" dpkg-buildpackage -b -us -uc
    )
done

for package in kwin-common kwin-data kwin-wayland libkwin6 xwayland; do
    case $package in
        kwin-data) version=$kwin_version; package_arch=all ;;
        xwayland) version=$xwayland_version; package_arch=arm64 ;;
        *) version=$kwin_version; package_arch=arm64 ;;
    esac
    version+=$package_revision
    deb=${package}_${version#*:}_${package_arch}.deb
    [[ $(dpkg-deb -f "$deb" Package) == "$package" ]]
    [[ $(dpkg-deb -f "$deb" Architecture) == "$package_arch" ]]
    [[ $(dpkg-deb -f "$deb" Version) == "$version" ]]
    cp -- "$deb" debs/
done

for package in kwin-wayland libkwin6 xwayland; do
    dpkg-deb -x debs/"$package"_*.deb verify
done
grep -aq 'ANLAND_SOCKET' verify/usr/bin/kwin_wayland
grep -aq 'AnlandBackend' verify/usr/lib/aarch64-linux-gnu/libkwin.so.6.6.7
grep -aq 'XWAYLAND_GBM_DEVICE' verify/usr/bin/Xwayland
(cd debs && sha256sum -- ./*.deb >SHA256SUMS)
printf 'Anland ARM64 packages: %s/debs\n' "$out"
