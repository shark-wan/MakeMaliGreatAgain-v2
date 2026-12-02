#!/usr/bin/env bash
# Package the staged Mesa 27 Kbase/Kraid runtime for the Ubuntu ARM64 rootfs.
set -euo pipefail

if (( $# != 2 )); then
    printf 'Usage: %s MESA_BUILD_DIRECTORY NEW_OUTPUT_DIRECTORY\n' "${0##*/}" >&2
    exit 2
fi

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
command -v jq >/dev/null || die 'install jq to validate and write ICD manifests'

build=$(realpath -e -- "$1")
out=$(realpath -m -- "$2")
stage=$build/stage
prefix=/opt/mmga/mesa-27
libdir=$prefix/lib/aarch64-linux-gnu
docdir=/usr/share/doc/mmga-mesa-wayland
icd_manifest=$prefix/share/vulkan/icd.d/panfrost_icd.aarch64.json
egl_manifest=$prefix/share/glvnd/egl_vendor.d/50_mesa.json

version=$(sed -n 's/^mesa_version=//p' "$build/BUILD-INPUTS.txt")
commit=$(sed -n 's/^mesa_commit=//p' "$build/BUILD-INPUTS.txt")
variant=$(sed -n 's/^mesa_variant=//p' "$build/BUILD-INPUTS.txt")
[[ $version =~ ^27\.[0-9]+\.[0-9]+-devel$ && $commit =~ ^[0-9a-f]{40}$ ]] ||
    die 'expected Mesa 27 version and a full Git commit in BUILD-INPUTS.txt'
[[ -z $variant || $variant == nc-import-fast-path ]] || die 'unexpected Mesa build variant'
[[ -s $build/BUILD-TOOLS.txt && -s $build/STAGE-SHA256SUMS ]] || die 'missing build provenance'
(
    cd "$stage"
    sha256sum --quiet --strict --check "$build/STAGE-SHA256SUMS"
)

for runtime_file in "$libdir/libvulkan_panfrost.so" "$libdir/libEGL_mesa.so.0" \
    "$libdir/libGLX_mesa.so.0" "$libdir/libgallium-$version.so" \
    "$libdir/libgbm.so.1" "$libdir/dri/zink_dri.so" \
    "$libdir/gbm/dri_gbm.so" "$icd_manifest" "$egl_manifest"; do
    [[ -s $stage$runtime_file ]] || die "missing staged file $runtime_file"
done
jq -e --arg path "$libdir/libvulkan_panfrost.so" '.ICD.library_path == $path' \
    "$stage$icd_manifest" >/dev/null || die 'Vulkan manifest does not reference the packaged PanVK ICD'

mkdir -- "$out"
package_root=$(mktemp -d -- "$out/.package.XXXXXXXX")
trap 'rm -rf -- "$package_root"' EXIT

install -d "$package_root/DEBIAN" "$package_root/etc/ld.so.conf.d" \
    "$package_root/etc/mmga" "$package_root$docdir" "$package_root$(dirname "$libdir")" \
    "$package_root$prefix/share"

cp -a -- "$stage$libdir" "$package_root$libdir"
for subtree in drirc.d glvnd vulkan; do
    if [[ -d $stage$prefix/share/$subtree ]]; then
        cp -a -- "$stage$prefix/share/$subtree" "$package_root$prefix/share/"
    fi
done
rm -rf -- "$package_root$libdir/pkgconfig" "$package_root$libdir/cmake"
find "$package_root$libdir" -maxdepth 1 -type l -name '*.so' ! -name libvulkan_panfrost.so -delete
jq --arg path "$libdir/libEGL_mesa.so.0" '.ICD.library_path = $path' \
    "$stage$egl_manifest" >"$package_root$egl_manifest"

cat >"$package_root/etc/mmga/graphics.env" <<CONFIG
MESA_LOADER_DRIVER_OVERRIDE=zink
LIBGL_DRIVERS_PATH=$libdir/dri
MESA_LOADER_DRIVER_DIR=$libdir/dri
GBM_BACKEND=dri
GBM_BACKENDS_PATH=$libdir/gbm
VK_DRIVER_FILES=$icd_manifest
__EGL_VENDOR_LIBRARY_FILENAMES=$egl_manifest
MMGA_EGL_WAYLAND_KOPPER=1
CONFIG
printf '%s\n' "$libdir" >"$package_root/etc/ld.so.conf.d/00-mmga-graphics.conf"
install -m 0644 "$build/BUILD-INPUTS.txt" "$build/BUILD-TOOLS.txt" "$build/STAGE-SHA256SUMS" "$package_root$docdir/"
git -C "$build/source" show "$commit:docs/license.rst" >"$package_root$docdir/copyright"
git -C "$build/source" archive "$commit" licenses | tar -xf - -C "$package_root$docdir"

package_version=${version/-devel/~devel}+git${commit:0:12}-2
if [[ $variant == nc-import-fast-path ]]; then package_version+=~ncfast1; fi
cat >"$package_root/DEBIAN/control" <<CONTROL
Package: mmga-mesa-wayland
Version: $package_version
Architecture: arm64
Maintainer: MakeMaliGreatAgain
Depends: libc6 (>= 2.43), libdisplay-info3, libdrm2, libegl1, libexpat1, libgcc-s1, libgl1, libglvnd0, libglx0, libstdc++6, libudev1, libvulkan1, libwayland-client0 (>= 1.24.0), libwayland-server0, libx11-6, libx11-xcb1, libxcb1, libxcb-dri3-0, libxcb-glx0, libxcb-keysyms1, libxcb-present0, libxcb-randr0, libxcb-shm0, libxcb-sync1, libxcb-xfixes0, libxext6, libxshmfence1, libxxf86vm1, libzstd1, zlib1g
Description: Mesa 27 PanVK on Mali kbase, Kraid and Zink for MMGA
CONTROL
printf '/etc/mmga/graphics.env\n/etc/ld.so.conf.d/00-mmga-graphics.conf\n' >"$package_root/DEBIAN/conffiles"
printf 'activate-noawait ldconfig\n' >"$package_root/DEBIAN/triggers"

(
    cd "$package_root"
    find . -path ./DEBIAN -prune -o -type f -print0 |
        LC_ALL=C sort -z | xargs -0 md5sum -- >DEBIAN/md5sums
)
if [[ -z ${SOURCE_DATE_EPOCH:-} ]]; then
    export SOURCE_DATE_EPOCH
    SOURCE_DATE_EPOCH=$(git -C "$build/source" show -s --format=%ct "$commit")
fi
package=mmga-mesa-wayland_${package_version}_arm64.deb
dpkg-deb --root-owner-group -Zxz --build "$package_root" "$out/$package"
(
    cd "$out"
    sha256sum -- "$package" >"$package.sha256"
)
