#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
base=${ROOTFS_BASE:-/root/MakeMaliGreatAgain/build/anland/plasma.f3vpQqJI/rootfs}
debs=${ROOTFS_DEBS:-/root/MakeMaliGreatAgain/build/anland/build.yNIRs3vh/rootfs/build}
prefix=${MESA_PREFIX:?set MESA_PREFIX to the tested Mesa/Wayland build directory}
opencl_deb=${ROOTFS_OPENCL_DEB:?set ROOTFS_OPENCL_DEB to the packaged arm64 clvk ICD}
vaapi_deb=${ROOTFS_VAAPI_DEB:-}
anland_kopper=${ROOTFS_ANLAND_KOPPER:-0}
mesa_package_version=26.3.0-devel+wayland1.26.0
opencl_icd=/etc/OpenCL/vendors/mmga-clvk.icd
out=${ROOTFS_OUT:-$project/build/rootfs/run.$(date -u +%Y%m%dT%H%M%S%NZ)}
artifact=$out/mmga-rootfs-debian13-arm64.tar.zst
draft=$out/draft
jobs=${JOBS:-2}
mesa=/opt/mmga/mesa-26.3.0
wayland=/opt/mmga/wayland-1.26.0
mesa_lib=$mesa/lib/aarch64-linux-gnu
desktop_user=mmga
desktop_uid=${ROOTFS_UID:-62000}
gpu_group=droidspaces-gpu
gpu_gid=786

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*"; }

[[ $(uname -m) == aarch64 ]] || die 'aarch64 host required'
[[ $jobs =~ ^[1-2]$ ]] || die 'JOBS must be 1 or 2'
case $anland_kopper in
    0) ;;
    1) mesa_package_version+=-1 ;;
    *) die 'ROOTFS_ANLAND_KOPPER must be 0 or 1' ;;
esac
[[ -d $base ]] || die "missing base: $base"
[[ -d $prefix/stage/usr/lib/aarch64-linux-gnu ]] || die 'missing Mesa stage'
[[ -d $prefix/wayland-prefix/lib ]] || die 'missing Wayland prefix'
[[ -f $opencl_deb && $(dpkg-deb -f "$opencl_deb" Package) == mmga-clvk &&
    $(dpkg-deb -f "$opencl_deb" Architecture) == arm64 ]] ||
    die 'ROOTFS_OPENCL_DEB must name an mmga-clvk ARM64 package'
if [[ -n $vaapi_deb ]]; then
    [[ -f $vaapi_deb && $(dpkg-deb -f "$vaapi_deb" Package) == mmga-vaapi &&
        $(dpkg-deb -f "$vaapi_deb" Architecture) == arm64 ]] ||
        die 'ROOTFS_VAAPI_DEB must name an mmga-vaapi ARM64 package'
fi
for deb in \
    kwin-common_6.3.6-1+deb13u1_arm64.deb \
    kwin-data_6.3.6-1+deb13u1_all.deb \
    libkwin6_6.3.6-1+deb13u1_arm64.deb \
    kwin-wayland_6.3.6-1+deb13u1_arm64.deb \
    xwayland_24.1.6-1_arm64.deb; do
    [[ -f $debs/$deb ]] || die "missing package: $debs/$deb"
done
[[ ! -e $out ]] || die "output already exists: $out"

mkdir -p "$draft"
log "copying independent base"
rsync -aHAX --numeric-ids "$base/" "$draft/"

log "validating five local packages"
packages=(
    kwin-common_6.3.6-1+deb13u1_arm64.deb
    kwin-data_6.3.6-1+deb13u1_all.deb
    libkwin6_6.3.6-1+deb13u1_arm64.deb
    kwin-wayland_6.3.6-1+deb13u1_arm64.deb
    xwayland_24.1.6-1_arm64.deb
)
expected=(
    $'kwin-common\n4:6.3.6-1+deb13u1\narm64'
    $'kwin-data\n4:6.3.6-1+deb13u1\nall'
    $'libkwin6\n4:6.3.6-1+deb13u1\narm64'
    $'kwin-wayland\n4:6.3.6-1+deb13u1\narm64'
    $'xwayland\n2:24.1.6-1\narm64'
)
: >"$out/packages.sha256"
for i in "${!packages[@]}"; do
    deb=$debs/${packages[$i]}
    pkg=$(dpkg-deb -f "$deb" Package)
    ver=$(dpkg-deb -f "$deb" Version)
    arch=$(dpkg-deb -f "$deb" Architecture)
    [[ "$pkg"$'\n'"$ver"$'\n'"$arch" == "${expected[$i]}" ]] ||
        die "unexpected package identity: $deb ($pkg $ver $arch)"
    sha256sum "$deb" >>"$out/packages.sha256"
done

log "installing five packages normally in chroot"
for deb in "${packages[@]}"; do cp -- "$debs/$deb" "$draft/"; done
chroot "$draft" /usr/bin/env \
    DEBIAN_FRONTEND=noninteractive LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin \
    /bin/bash -s <<'CHROOT_INSTALL'
set -euo pipefail
dpkg -i /kwin-common_*.deb /kwin-data_*.deb /libkwin6_*.deb /kwin-wayland_*.deb /xwayland_*.deb
dpkg-query -W -f='${Package}\t${Version}\t${Status}\n' kwin-common kwin-data libkwin6 kwin-wayland xwayland
CHROOT_INSTALL
for deb in "${packages[@]}"; do [[ ! -e $draft/$deb ]] || unlink "$draft/$deb"; done

log "creating non-root desktop identity and GPU supplementary group"
chroot "$draft" /usr/bin/env LC_ALL=C ROOTFS_UID="$desktop_uid" PATH=/usr/sbin:/usr/bin:/sbin:/bin /bin/bash -c '
set -euo pipefail
if ! getent group droidspaces-gpu >/dev/null; then groupadd -g 786 -r droidspaces-gpu; fi
test "$(getent group droidspaces-gpu | cut -d: -f3)" = 786
if ! getent group mmga >/dev/null; then
    groupadd -g "$ROOTFS_UID" mmga
else
    test "$(getent group mmga | cut -d: -f3)" = "$ROOTFS_UID" || groupmod -g "$ROOTFS_UID" mmga
fi
if ! getent passwd mmga >/dev/null; then
    useradd -m -u "$ROOTFS_UID" -g mmga -s /bin/bash -c "MMGA Desktop" mmga
fi
usermod -u "$ROOTFS_UID" -g mmga mmga
test "$(id -u mmga)" = "$ROOTFS_UID"
test "$(id -g mmga)" = "$ROOTFS_UID"
usermod -a -G droidspaces-gpu mmga
test "$(id -Gn mmga | tr " " "\n" | grep -cx droidspaces-gpu)" = 1
passwd -l mmga >/dev/null
'

log "installing managed Mesa and Wayland"
mkdir -p "$draft$mesa" "$draft$wayland" "$draft/opt/mmga/bin"
install -m 0755 "$project/scripts/start-anland-plasma.sh" "$draft/opt/mmga/bin/start-anland-plasma"
rsync -aHAX --numeric-ids "$prefix/stage/usr/" "$draft$mesa/"
rsync -aHAX --numeric-ids "$prefix/wayland-prefix/" "$draft$wayland/"
mkdir -p "$draft$mesa/dri" "$draft$mesa/gbm" "$draft/usr/share/vulkan/icd.d" \
    "$draft/usr/share/glvnd/egl_vendor.d" "$draft/etc/ld.so.conf.d" \
    "$draft/usr/local/libexec/mmga" "$draft/etc/mmga"
cp -a "$prefix/stage/usr/lib/aarch64-linux-gnu/dri/libdril_dri.so" "$draft$mesa/dri/"
cp -a "$prefix/stage/usr/lib/aarch64-linux-gnu/gbm/dri_gbm.so" "$draft$mesa/gbm/"
ln -sfn libdril_dri.so "$draft$mesa/dri/zink_dri.so"
for soname in libEGL_mesa.so.0 libGLX_mesa.so.0 libgbm.so.1 libgallium-26.3.0-devel.so; do
    cp -a "$prefix/stage/usr/lib/aarch64-linux-gnu/$soname" "$draft$mesa_lib/"
done

printf '%s\n' \
  "$mesa_lib" \
  "$wayland/lib" >"$draft/etc/ld.so.conf.d/00-mmga-graphics.conf"
printf '%s\n' \
  '{"file_format_version":"1.0.0","ICD":{"library_path":"/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so","api_version":"1.4.363"}}' \
  >"$draft/usr/share/vulkan/icd.d/mmga-panvk.json"
printf '%s\n' \
  '{"file_format_version":"1.0.0","ICD":{"library_path":"/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libEGL_mesa.so.0"}}' \
  >"$draft/usr/share/glvnd/egl_vendor.d/50_mmga_mesa.json"
printf '%s\n' \
  'MESA_LOADER_DRIVER_OVERRIDE=zink' \
  'LIBGL_DRIVERS_PATH=/opt/mmga/mesa-26.3.0/dri' \
  'MESA_LOADER_DRIVER_DIR=/opt/mmga/mesa-26.3.0/dri' \
  'GBM_BACKEND=dri' \
  'GBM_BACKENDS_PATH=/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/gbm' \
  'VK_DRIVER_FILES=/usr/share/vulkan/icd.d/mmga-panvk.json' \
  '__EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mmga_mesa.json' \
  >"$draft/etc/mmga/graphics.env"
if [[ $anland_kopper == 1 ]]; then
    # Keep the device-specific coherency diagnostic out of the package.
    printf '%s\n' 'MMGA_EGL_WAYLAND_KOPPER=1' 'PANVK_KBASE_DRI3=1' \
        >>"$draft/etc/mmga/graphics.env"
fi
chmod 0644 "$draft/etc/mmga/graphics.env"

gcc -O2 -Wall -Wextra -Werror "$project/tests/rootfs-loader-probe.c" -o "$draft/usr/local/libexec/mmga/loader-probe" -ldl
chroot "$draft" ldconfig
chroot "$draft" /usr/bin/env LC_ALL=C /usr/sbin/ldconfig

log "installing managed Mesa/Wayland dpkg package"
tmp_pkg=$out/mmga-mesa-wayland
mkdir -p "$tmp_pkg/DEBIAN"
cat >"$tmp_pkg/DEBIAN/control" <<PKG
Package: mmga-mesa-wayland
Version: $mesa_package_version
Architecture: arm64
Maintainer: MMGA rootfs track
Description: pinned PanVK/Zink Mesa and matching Wayland 1.26 runtime
PKG
mkdir -p "$tmp_pkg/opt/mmga" "$tmp_pkg/etc/ld.so.conf.d" "$tmp_pkg/usr/share/vulkan/icd.d" "$tmp_pkg/usr/share/glvnd/egl_vendor.d"
# package only the managed paths created above; the existing base remains dpkg-managed
rsync -aHAX --numeric-ids "$draft/opt/mmga/" "$tmp_pkg/opt/mmga/"
rsync -aHAX --numeric-ids "$draft/etc/mmga/" "$tmp_pkg/etc/mmga/"
rsync -aHAX --numeric-ids "$draft/etc/ld.so.conf.d/00-mmga-graphics.conf" "$tmp_pkg/etc/ld.so.conf.d/"
rsync -aHAX --numeric-ids "$draft/usr/share/vulkan/icd.d/mmga-panvk.json" "$tmp_pkg/usr/share/vulkan/icd.d/"
rsync -aHAX --numeric-ids "$draft/usr/share/glvnd/egl_vendor.d/50_mmga_mesa.json" "$tmp_pkg/usr/share/glvnd/egl_vendor.d/"
dpkg-deb --build --root-owner-group "$tmp_pkg" "$out/mmga-mesa-wayland_${mesa_package_version}_arm64.deb"
cp "$out/mmga-mesa-wayland_${mesa_package_version}_arm64.deb" "$draft/mmga-mesa-wayland_${mesa_package_version}_arm64.deb"
chroot "$draft" /usr/bin/env DEBIAN_FRONTEND=noninteractive LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin /bin/bash -c 'dpkg -i /mmga-mesa-wayland_*.deb'
chroot "$draft" /usr/bin/env LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin ldconfig
unlink "$draft/mmga-mesa-wayland_${mesa_package_version}_arm64.deb"

log "installing managed clvk ICD"
sha256sum "$opencl_deb" >>"$out/packages.sha256"
install -m 0644 "$opencl_deb" "$draft/mmga-clvk.deb"
chroot "$draft" /usr/bin/env DEBIAN_FRONTEND=noninteractive LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin \
    /usr/bin/dpkg -i /mmga-clvk.deb
unlink "$draft/mmga-clvk.deb"
opencl_vendor=$(<"$draft$opencl_icd")
case $opencl_vendor in
    /usr/lib/aarch64-linux-gnu/mmga/libclvk.so|/opt/mmga/opencl/lib/libclvk.so) ;;
    *) die 'unexpected clvk vendor path' ;;
esac
chroot "$draft" /usr/bin/sha256sum -c /usr/share/doc/mmga-clvk/vendor.sha256

if [[ -n $vaapi_deb ]]; then
    log "installing opt-in VA-API bridge"
    sha256sum "$vaapi_deb" >>"$out/packages.sha256"
    install -m 0644 "$vaapi_deb" "$draft/mmga-vaapi.deb"
    chroot "$draft" /usr/bin/env DEBIAN_FRONTEND=noninteractive LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin \
        dpkg -i /mmga-vaapi.deb
    unlink "$draft/mmga-vaapi.deb"
    chroot "$draft" /usr/bin/sha256sum -c /usr/share/doc/mmga-vaapi/runtime.sha256
fi

log "runtime loader verification"
dso="$mesa_lib/libvulkan_panfrost.so"
probe_out=$(chroot "$draft" /usr/bin/env -i PATH=/usr/bin:/bin \
    /usr/local/libexec/mmga/loader-probe "$dso")
printf '%s\n' "$probe_out"
grep -q '^WL_FIXES_DSO=/opt/mmga/wayland-1.26.0/lib/libwayland-client.so.0$' <<<"$probe_out" ||
    die 'wl_fixes_interface did not resolve from managed Wayland'
ldd_out=$(chroot "$draft" /usr/bin/env -i PATH=/usr/bin:/bin /usr/bin/ldd "$dso")
printf '%s\n' "$ldd_out"
grep -q "$wayland/lib/libwayland-client.so.0" <<<"$ldd_out" ||
    die 'PanVK does not resolve managed Wayland 1.26'
if grep -q '/root/MakeMaliGreatAgain\|/root/mmga-sessions' <<<"$ldd_out"; then
    die 'runtime resolves an external build path'
fi

log "validating installed metadata and permissions"
chroot "$draft" /usr/bin/env LC_ALL=C ROOTFS_UID="$desktop_uid" PATH=/usr/sbin:/usr/bin:/sbin:/bin /bin/bash -s <<'CHROOT_CHECK'
set -euo pipefail
dpkg-query -W -f='${Package}\t${Version}\t${Status}\n' kwin-common kwin-data libkwin6 kwin-wayland xwayland |
    grep -q "install ok installed"
test -x /usr/bin/kwin_wayland
test -x /usr/bin/Xwayland
test -L /usr/lib/aarch64-linux-gnu/libEGL.so.1
test -L /usr/lib/aarch64-linux-gnu/libGL.so.1
test -L /usr/lib/aarch64-linux-gnu/libvulkan.so.1
test "$(id -u mmga)" = "$ROOTFS_UID"
test "$(getent group droidspaces-gpu | cut -d: -f3)" = 786
id -Gn mmga | tr " " "\n" | grep -qx droidspaces-gpu
test ! -e /etc/sudoers.d/mmga
test "$(stat -c %a /opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so)" = 755
test -f /opt/mmga/mesa-26.3.0/dri/libdril_dri.so
test -L /opt/mmga/mesa-26.3.0/dri/zink_dri.so
test -f /opt/mmga/mesa-26.3.0/gbm/dri_gbm.so
test -f /opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/gbm/dri_gbm.so
dpkg -S /opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so | grep -q '^mmga-mesa-wayland:'
dpkg -S /opt/mmga/wayland-1.26.0/lib/libwayland-client.so.0.26.0 | grep -q '^mmga-mesa-wayland:'
CHROOT_CHECK

log "writing reproducibility manifest"
panvk_dso_sha=$(sha256sum "$draft$mesa_lib/libvulkan_panfrost.so" | cut -d' ' -f1)
egl_dso_sha=$(sha256sum "$draft$mesa_lib/libEGL_mesa.so.0" | cut -d' ' -f1)
if [[ -r $prefix/BUILD-PROVENANCE.txt ]]; then
    recorded_panvk_sha=$(awk '$2 == "usr/lib/aarch64-linux-gnu/libvulkan_panfrost.so" {print $1}' \
        "$prefix/BUILD-PROVENANCE.txt")
    [[ $panvk_dso_sha == "$recorded_panvk_sha" ]] || die 'PanVK stage hash disagrees with build provenance'
    cp -- "$prefix/BUILD-PROVENANCE.txt" "$out/PANVK-BUILD-PROVENANCE.txt"
fi
cat >"$out/MANIFEST.txt" <<MANIFEST
created_utc=$(date -u +%FT%TZ)
base=$base
base_os=Debian 13 trixie
debs=$debs
mesa_wayland=$prefix
mesa_commit=5a07217f034b3e50d8c7c7794f97a2df1742613b
wayland_commit=87cc8a8728a923fc57938faa81ba0e74f34ecdc7
profile=g615-v11-csf
patch_series=sha256:9feec2a2a9f35bc0b92b8546efc0d25b71ce9388d531890e3614eea8928f6885
desktop_user=$desktop_user:$desktop_uid
gpu_group=$gpu_group:$gpu_gid
mesa_prefix=$mesa
panvk_dso_sha256=$panvk_dso_sha
egl_dso_sha256=$egl_dso_sha
mesa_package_version=$mesa_package_version
anland_kopper=$anland_kopper
wayland_prefix=$wayland
vulkan_icd=/usr/share/vulkan/icd.d/mmga-panvk.json
egl_vendor=/usr/share/glvnd/egl_vendor.d/50_mmga_mesa.json
MANIFEST
printf 'opencl_icd=%s\nopencl_vendor=%s\nopencl_package_version=%s\nopencl_vendor_sha256=%s\n' \
    "$opencl_icd" "$opencl_vendor" "$(dpkg-deb -f "$opencl_deb" Version)" \
    "$(sha256sum "$draft$opencl_vendor" | cut -d' ' -f1)" >>"$out/MANIFEST.txt"
if [[ -n $vaapi_deb ]]; then
    printf 'vaapi_package_version=%s\n' "$(dpkg-deb -f "$vaapi_deb" Version)" >>"$out/MANIFEST.txt"
    cat "$draft/usr/share/doc/mmga-vaapi/runtime.sha256" >"$out/vaapi.sha256"
fi

log "removing transient package files and caches"
for deb in "${packages[@]}"; do [[ ! -e $draft/$deb ]] || unlink "$draft/$deb"; done
find "$draft/var/cache/apt" -type f -delete 2>/dev/null || true

log "archiving complete rootfs"
tar --xattrs --xattrs-include='*' -C "$draft" -I "zstd -T$jobs" -cf "$artifact" .
tar --xattrs --xattrs-include='*' -tf "$artifact" >"$out/archive.list"
grep -qx './etc/os-release' "$out/archive.list" || die 'archive lacks /etc/os-release'
grep -qx './usr/bin/kwin_wayland' "$out/archive.list" || die 'archive lacks kwin_wayland'
grep -qx './opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so' "$out/archive.list" ||
    die 'archive lacks managed PanVK'
grep -qx './opt/mmga/wayland-1.26.0/lib/libwayland-client.so.0.26.0' "$out/archive.list" ||
    die 'archive lacks managed Wayland'
grep -Fxq ".$opencl_icd" "$out/archive.list" || die 'archive lacks managed clvk ICD'
grep -Fxq ".$opencl_vendor" "$out/archive.list" || die 'archive lacks managed clvk vendor library'
if [[ -n $vaapi_deb ]]; then
    grep -Fxq './usr/bin/mmga-vaapi' "$out/archive.list" || die 'archive lacks VA-API launcher'
    grep -Fxq './usr/lib/aarch64-linux-gnu/mmga-vaapi/dri/termuxva_drv_video.so' "$out/archive.list" ||
        die 'archive lacks private termux-va driver'
fi
if grep -qE '^\./(kwin-common|kwin-data|libkwin6|kwin-wayland|xwayland|mmga-clvk|mmga-vaapi)(_[^/]*)?\.deb$' "$out/archive.list"; then
    die 'archive contains transient package files'
fi
sha256sum "$artifact" >"$artifact.sha256"
log "artifact: $artifact"
cat "$artifact.sha256"
