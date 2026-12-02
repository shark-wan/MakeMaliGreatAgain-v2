#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
artifact=${1:?usage: verify-rootfs.sh ARTIFACT [EXPECTED_SHA256]}
expected=${2:-}
desktop_uid=${ROOTFS_UID:-62000}
work=${VERIFY_OUT:-$project/build/rootfs-verify/$(date -u +%Y%m%dT%H%M%SZ)}
root=$work/root
log=$work/verify.log
db=$root/var/lib/dpkg

log_msg() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" | tee -a "$log"; }
die() { log_msg "FAIL: $*"; exit 1; }

require_owner() {
    local package=$1 path=$2 owner
    owner=$(dpkg-query --admindir="$db" -S "$path") || die "no package owner: $path"
    [[ $owner == "$package: $path" || $owner == "$package:arm64: $path" ]] ||
        die "package ownership mismatch: $path ($owner)"
    printf '%s\n' "$owner" | tee -a "$work/ownership.txt"
}

mkdir -p "$work"
[[ -f $artifact ]] || die "missing artifact: $artifact"
[[ $desktop_uid =~ ^[1-9][0-9]*$ ]] || die 'ROOTFS_UID must be a non-root UID'
mkdir -p "$root"
[[ ! -e $root/usr ]] || die "verification root already populated: $root"

log_msg "checking sha256"
sha256sum "$artifact" | tee "$work/artifact.sha256"
if [[ -n $expected ]]; then
    actual=$(cut -d' ' -f1 "$work/artifact.sha256")
    [[ $actual == "$expected" ]] || die "sha256 mismatch: $actual != $expected"
fi

launcher_source=$project/scripts/start-anland-plasma.sh
log_msg "checking repository Anland Plasma launcher syntax"
bash -n "$launcher_source" || die 'repository Anland Plasma launcher syntax invalid'

log_msg "extracting"
tar --xattrs --xattrs-include='*' -xf "$artifact" -C "$root"
grep -q '^VERSION_ID="13"$' "$root/etc/os-release" || die 'not Debian 13'

log_msg "checking package versions"
dpkg-query --admindir="$root/var/lib/dpkg" -W -f='${Package}\t${Version}\t${Status}\n' \
    kwin-common kwin-data libkwin6 kwin-wayland xwayland mmga-mesa-wayland | tee "$work/packages.txt"
grep -q $'^kwin-common\t4:6.3.6-1+deb13u1\tinstall ok installed$' "$work/packages.txt" || die 'kwin-common mismatch'
grep -q $'^kwin-data\t4:6.3.6-1+deb13u1\tinstall ok installed$' "$work/packages.txt" || die 'kwin-data mismatch'
grep -q $'^libkwin6\t4:6.3.6-1+deb13u1\tinstall ok installed$' "$work/packages.txt" || die 'libkwin6 mismatch'
grep -q $'^kwin-wayland\t4:6.3.6-1+deb13u1\tinstall ok installed$' "$work/packages.txt" || die 'kwin-wayland mismatch'
grep -q $'^xwayland\t2:24.1.6-1\tinstall ok installed$' "$work/packages.txt" || die 'xwayland mismatch'
mesa_package_version=26.3.0-devel+wayland1.26.0
if [[ ${REQUIRE_ANLAND_KOPPER:-0} == 1 ]]; then
    mesa_package_version+=-1
fi
grep -Fxq "mmga-mesa-wayland"$'\t'"$mesa_package_version"$'\tinstall ok installed' \
    "$work/packages.txt" || die 'mmga-mesa-wayland mismatch'

opencl_icd=/etc/OpenCL/vendors/mmga-clvk.icd
opencl_loader=/usr/lib/aarch64-linux-gnu/libOpenCL.so.1
if [[ ${REQUIRE_OPENCL:-0} == 1 || -n ${EXPECTED_CLVK_SHA256:-} || -e $root$opencl_icd ||
      -e $root/usr/lib/aarch64-linux-gnu/mmga/libclvk.so || -e $root/opt/mmga/opencl/lib/libclvk.so ]] ||
    dpkg-query --admindir="$db" -W mmga-clvk >/dev/null 2>&1; then
    log_msg "checking managed clvk ICD and Debian loader"
    for package in mmga-clvk ocl-icd-libopencl1:arm64; do
        status=$(dpkg-query --admindir="$db" -W -f='${Architecture}:${Status}' "$package")
        [[ $status == 'arm64:install ok installed' ]] || die "$package is not installed for arm64"
    done
    [[ -f $root$opencl_icd && ! -L $root$opencl_icd ]] || die 'missing OpenCL ICD manifest'
    opencl_vendor=$(<"$root$opencl_icd")
    case $opencl_vendor in
        /usr/lib/aarch64-linux-gnu/mmga/libclvk.so|/opt/mmga/opencl/lib/libclvk.so) ;;
        *) die 'unexpected clvk vendor path' ;;
    esac
    cmp -s "$root$opencl_icd" <(printf '%s\n' "$opencl_vendor") || die 'wrong clvk ICD manifest'
    for path in "$opencl_icd" "$opencl_vendor"; do
        [[ -f $root$path && ! -L $root$path ]] || die "missing OpenCL package file: $path"
        [[ $(stat -c '%a %u:%g' "$root$path") == '644 0:0' ]] ||
            die "OpenCL package file must be mode 0644 and root-owned: $path"
        require_owner mmga-clvk "$path"
    done
    [[ -r $root$opencl_loader && ! $root$opencl_loader -ef $root$opencl_vendor ]] ||
        die 'vendor and loader must be distinct files'
    loader_owner=$(dpkg-query --admindir="$db" -S "$opencl_loader")
    [[ $loader_owner == "ocl-icd-libopencl1:arm64: $opencl_loader" ]] ||
        die 'wrong system OpenCL loader'
    actual_clvk=$(sha256sum "$root$opencl_vendor" | cut -d' ' -f1)
    [[ $actual_clvk == "${EXPECTED_CLVK_SHA256:-$actual_clvk}" ]] || die 'clvk vendor DSO SHA256 mismatch'
    cmp -s "$root/usr/share/doc/mmga-clvk/sources.lock" "$project/opencl/sources.lock" ||
        die 'clvk package source lock differs from repository'
    printf '%s  %s\n' "$actual_clvk" "$opencl_vendor" | tee "$work/clvk.sha256"
    chroot "$root" /usr/bin/sha256sum -c /usr/share/doc/mmga-clvk/vendor.sha256 |
        tee "$work/opencl-vendor.sha256"
    chroot "$root" /usr/bin/env -i PATH=/usr/bin:/bin \
        /lib/ld-linux-aarch64.so.1 --list "$opencl_vendor" >"$work/clvk-dependencies.txt"
    if grep -qE 'not found|/root/MakeMaliGreatAgain|/root/mmga-sessions' "$work/clvk-dependencies.txt"; then
        die 'unresolved or external clvk dependency'
    fi
fi

vaapi_lib=/usr/lib/aarch64-linux-gnu/mmga-vaapi
vaapi_docs=/usr/share/doc/mmga-vaapi
if [[ ${REQUIRE_VAAPI:-0} == 1 || -e $root/usr/bin/mmga-vaapi ||
      -e $root$vaapi_lib || -e $root$vaapi_docs ]] ||
    dpkg-query --admindir="$db" -W mmga-vaapi >/dev/null 2>&1; then
    log_msg "checking private VA-API bridge and its packaged launcher"
    status=$(dpkg-query --admindir="$db" -W -f='${Architecture}:${Status}' mmga-vaapi)
    [[ $status == 'arm64:install ok installed' ]] || die 'mmga-vaapi is not installed for arm64'
    cmp -s "$root$vaapi_docs/sources.lock" "$project/vaapi/sources.lock" ||
        die 'VA-API package source lock differs from repository'
    cmp -s "$root/usr/bin/mmga-vaapi" "$project/vaapi/scripts/mmga-vaapi" ||
        die 'VA-API launcher differs from repository'
    for path in /usr/bin/mmga-vaapi "$vaapi_lib/dri/libgallium_drv_video.so" \
        "$vaapi_lib/libtva_drm_shim_wayland.so" "$vaapi_lib/dri/termuxva_drv_video.so"; do
        require_owner mmga-vaapi "$path"
        [[ $(stat -c '%u:%g' "$root$path") == 0:0 ]] || die "VA-API file is not root-owned: $path"
    done
    [[ -x $root/usr/bin/mmga-vaapi &&
        $(readlink "$root$vaapi_lib/dri/termuxva_drv_video.so") == libgallium_drv_video.so ]] ||
        die 'VA-API launcher or driver symlink is invalid'
    [[ ! -L $root$vaapi_lib/dri/libgallium_drv_video.so &&
        ! -L $root$vaapi_lib/libtva_drm_shim_wayland.so ]] || die 'VA-API DSO must be a real file'
    chroot "$root" /usr/bin/sha256sum -c "$vaapi_docs/runtime.sha256" | tee "$work/vaapi-verify.log"
    chroot "$root" /usr/bin/env -i PATH=/usr/bin:/bin \
        /usr/bin/sha256sum "$vaapi_lib/dri/libgallium_drv_video.so" "$vaapi_lib/libtva_drm_shim_wayland.so" |
        tee "$work/vaapi.sha256"
    cmp -s "$work/vaapi.sha256" "$root$vaapi_docs/runtime.sha256" || die 'wrong VA-API checksum manifest'
    for path in "$vaapi_lib/dri/libgallium_drv_video.so" "$vaapi_lib/libtva_drm_shim_wayland.so"; do
        chroot "$root" /usr/bin/env -i PATH=/usr/bin:/bin \
            /lib/ld-linux-aarch64.so.1 --list "$path" >"$work/${path##*/}.dependencies.txt"
    done
fi

log_msg "checking package ownership files"
for path in \
    /usr/bin/kwin_wayland \
    /opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so \
    /opt/mmga/wayland-1.26.0/lib/libwayland-client.so.0.26.0 \
    /etc/mmga/graphics.env \
    /opt/mmga/bin/start-anland-plasma; do
    case $path in
        /usr/bin/kwin_wayland) expected_owner=kwin-wayland ;;
        *) expected_owner=mmga-mesa-wayland ;;
    esac
    require_owner "$expected_owner" "$path"
done

log_msg "checking installed Anland Plasma launcher"
launcher=$root/opt/mmga/bin/start-anland-plasma
[[ -f $launcher ]] || die 'Anland Plasma launcher missing'
[[ $(stat -c %a "$launcher") == 755 ]] || die 'Anland Plasma launcher mode mismatch'
bash -n "$launcher" || die 'installed Anland Plasma launcher syntax invalid'
source_launcher_sha=$(sha256sum "$launcher_source" | cut -d' ' -f1)
installed_launcher_sha=$(sha256sum "$launcher" | cut -d' ' -f1)
printf '%s  scripts/start-anland-plasma.sh\n%s  /opt/mmga/bin/start-anland-plasma\n' \
    "$source_launcher_sha" "$installed_launcher_sha" | tee "$work/launcher.sha256"
[[ $installed_launcher_sha == "${EXPECTED_PACKAGE_LAUNCHER_SHA256:-$source_launcher_sha}" ]] ||
    die 'Packaged Plasma launcher SHA256 mismatch'

log_msg "checking managed Mesa/Wayland package"
[[ -f $root/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so ]] || die 'PanVK missing'
[[ -f $root/opt/mmga/wayland-1.26.0/lib/libwayland-client.so.0.26.0 ]] || die 'Wayland 1.26 missing'
[[ -L $root/opt/mmga/wayland-1.26.0/lib/libwayland-client.so.0 ]] || die 'Wayland SONAME link missing'
[[ $(readlink -f "$root/opt/mmga/wayland-1.26.0/lib/libwayland-client.so.0") == "$root/opt/mmga/wayland-1.26.0/lib/libwayland-client.so.0.26.0" ]] || die 'Wayland SONAME link is wrong'
[[ -f $root/opt/mmga/mesa-26.3.0/gbm/dri_gbm.so ]] || die 'GBM backend missing'
[[ -f $root/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/gbm/dri_gbm.so ]] || die 'GBM installed backend missing'
"${NM:-nm}" -D --defined-only "$root/opt/mmga/wayland-1.26.0/lib/libwayland-client.so.0.26.0" >"$work/wayland-client.nm"
grep -q wl_fixes_interface "$work/wayland-client.nm" || die 'wl_fixes_interface missing'
"${READELF:-readelf}" -Ws "$root/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so" >"$work/libvulkan_panfrost.readelf"
grep -q 'UND .*wl_fixes_interface' "$work/libvulkan_panfrost.readelf" || die 'PanVK does not require wl_fixes_interface'
[[ -L $root/usr/lib/aarch64-linux-gnu/libEGL.so.1 ]] || die 'GLVND EGL dispatch symlink missing'
[[ -L $root/usr/lib/aarch64-linux-gnu/libGL.so.1 ]] || die 'GLVND GL dispatch symlink missing'
[[ -L $root/usr/lib/aarch64-linux-gnu/libvulkan.so.1 ]] || die 'Vulkan loader symlink missing'
for f in \
    /usr/share/glvnd/egl_vendor.d/50_mmga_mesa.json \
    /usr/share/vulkan/icd.d/mmga-panvk.json \
    /etc/ld.so.conf.d/00-mmga-graphics.conf; do
    [[ -f $root$f ]] || die "missing $f"
done

log_msg "checking non-root desktop identity"
uid=$(awk -F: -v uid="$desktop_uid" '$3 == uid {print $1}' "$root/etc/passwd")
[[ $uid == mmga ]] || die "expected UID $desktop_uid user mmga, got '$uid'"
gid_user=$(awk -F: '$1 == "mmga" {print $4}' "$root/etc/passwd")
[[ $gid_user == "$desktop_uid" ]] || die "expected mmga primary GID $desktop_uid, got '$gid_user'"
gid=$(awk -F: '$1 == "droidspaces-gpu" {print $3}' "$root/etc/group")
[[ $gid == 786 ]] || die "droidspaces-gpu GID is '$gid', expected 786"
gpu_members=$(awk -F: '$1 == "droidspaces-gpu" {print $4}' "$root/etc/group")
grep -qE '(^|,)mmga(,|$)' <<<"$gpu_members" || die 'mmga is not in droidspaces-gpu'
chroot "$root" /usr/bin/env -i PATH=/usr/bin:/bin /usr/bin/id -Gn mmga >"$work/mmga.groups"
cat "$work/mmga.groups"
grep -qE '(^| )droidspaces-gpu( |$)' "$work/mmga.groups" || die 'runtime mmga group membership missing'
grep -q "^$uid:" "$root/etc/shadow" || die 'mmga shadow entry missing'
[[ ! -e $root/etc/sudoers.d/mmga ]] || die 'mmga must not have sudoers access'

log_msg "checking pinned binary SHA256"
expected_kwin=${EXPECTED_KWIN_SHA256:-a872ea8fe7b3d69d0aff5a6cb1ca978434df1d38e257f661a6a5ed7d3c7d7d79}
expected_panvk=${EXPECTED_PANVK_SHA256:-322089898c712f17815480f9b540d3748400acfbca20787013efea99f795c46c}
expected_wayland=${EXPECTED_WAYLAND_SHA256:-e0c81246f625ef57a78a277cba4ecf89e23c3285b32f00e9c8583e8bbd0d54af}
kwin_sha=$(sha256sum "$root/usr/bin/kwin_wayland" | cut -d' ' -f1)
panvk_sha=$(sha256sum "$root/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so" | cut -d' ' -f1)
wayland_sha=$(sha256sum "$root/opt/mmga/wayland-1.26.0/lib/libwayland-client.so.0.26.0" | cut -d' ' -f1)
printf '%s  /usr/bin/kwin_wayland\n%s  /opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so\n%s  /opt/mmga/wayland-1.26.0/lib/libwayland-client.so.0.26.0\n' \
    "$kwin_sha" "$panvk_sha" "$wayland_sha" | tee "$work/binaries.sha256"
[[ $kwin_sha == "$expected_kwin" ]] || die 'kwin_wayland SHA256 mismatch'
[[ $panvk_sha == "$expected_panvk" ]] || die 'PanVK SHA256 mismatch'
[[ $wayland_sha == "$expected_wayland" ]] || die 'Wayland SHA256 mismatch'

log_msg "checking graphics environment"
envfile=$root/etc/mmga/graphics.env
[[ -f $envfile ]] || die 'graphics.env missing'
[[ $(stat -c %a "$envfile") == 644 ]] || die 'graphics.env mode mismatch'
grep -q '^MESA_LOADER_DRIVER_OVERRIDE=zink$' "$envfile" || die 'graphics zink override missing'
grep -q '^LIBGL_DRIVERS_PATH=/opt/mmga/mesa-26.3.0/dri$' "$envfile" || die 'graphics LIBGL_DRIVERS_PATH mismatch'
grep -q '^MESA_LOADER_DRIVER_DIR=/opt/mmga/mesa-26.3.0/dri$' "$envfile" || die 'graphics MESA_LOADER_DRIVER_DIR mismatch'
grep -q '^GBM_BACKEND=dri$' "$envfile" || die 'graphics GBM_BACKEND mismatch'
grep -q '^GBM_BACKENDS_PATH=/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/gbm$' "$envfile" || die 'graphics GBM_BACKENDS_PATH mismatch'
grep -q '^VK_DRIVER_FILES=/usr/share/vulkan/icd.d/mmga-panvk.json$' "$envfile" || die 'graphics VK_DRIVER_FILES mismatch'
grep -q '^__EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mmga_mesa.json$' "$envfile" || die 'graphics EGL vendor mismatch'
if [[ ${REQUIRE_ANLAND_KOPPER:-0} == 1 ]]; then
    [[ -n ${EXPECTED_EGL_SHA256:-} ]] || die 'the Kopper profile requires EXPECTED_EGL_SHA256'
    grep -Fxq 'MMGA_EGL_WAYLAND_KOPPER=1' "$envfile" || die 'Kopper profile missing'
    grep -Fxq 'PANVK_KBASE_DRI3=1' "$envfile" || die 'DMA-BUF profile missing'
    if grep -q '^PANVK_KBASE_IMPORT_\(CLEAR\|SET\)=' "$envfile"; then
        die 'GPU import flag diagnostics must be supplied at runtime'
    fi
    egl=$root/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libEGL_mesa.so.0
    actual_egl=$(sha256sum "$egl" | cut -d' ' -f1)
    [[ $actual_egl == "$EXPECTED_EGL_SHA256" ]] || die 'Mesa EGL SHA256 mismatch'
    printf '%s  %s\n' "$actual_egl" "${egl#"$root"}" | tee -a "$work/binaries.sha256"
fi

log_msg "checking kwin_wayland --anland"
chroot "$root" /usr/bin/env -i PATH=/usr/bin:/bin LC_ALL=C.UTF-8 \
    /usr/bin/kwin_wayland --help >"$work/kwin-help.txt" 2>&1
grep -q '^  --anland ' "$work/kwin-help.txt" || die 'kwin_wayland --anland missing'

log_msg "checking GBM backend loader path"
gbm_probe=$work/gbm-backend-probe
# With ARM64 binfmt configured on a non-ARM64 host, set CC, NM and READELF to ARM64 tools.
"${CC:-gcc}" -O2 -Wall -Wextra -Werror "$project/tests/gbm-backend-probe.c" -o "$gbm_probe" -ldl
mkdir -p "$root/tmp/mmga-gbm-probe"
cp -- "$gbm_probe" "$root/tmp/mmga-gbm-probe/probe"
rm -f "$root"/tmp/mmga-gbm-probe/loader.*
chroot "$root" /usr/bin/env -i PATH=/usr/bin:/bin \
    LD_DEBUG=libs LD_DEBUG_OUTPUT=/tmp/mmga-gbm-probe/loader \
    GBM_BACKEND=dri \
    GBM_BACKENDS_PATH=/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/gbm \
    /tmp/mmga-gbm-probe/probe >"$work/gbm-probe.txt" 2>&1
cat "$work/gbm-probe.txt"
grep -q '^LIBGBM_DSO=/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libgbm.so.1$' "$work/gbm-probe.txt" ||
    die 'GBM loader did not resolve managed libgbm'
find "$root/tmp/mmga-gbm-probe" -maxdepth 1 -name 'loader.*' -type f -exec cat {} + >"$work/gbm-loader.txt"
grep -q 'calling init: /opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/gbm/dri_gbm.so' "$work/gbm-loader.txt" ||
    die 'GBM_BACKEND=dri did not load dri_gbm.so from GBM_BACKENDS_PATH'
unlink "$root/tmp/mmga-gbm-probe/probe"

log_msg "running chroot dynamic loader probe (no Vulkan instance, no GPU workload)"
chroot "$root" /usr/bin/env -i PATH=/usr/bin:/bin \
    /usr/local/libexec/mmga/loader-probe \
    /opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so >"$work/loader.txt" 2>&1
cat "$work/loader.txt" | tee -a "$log"
grep -q '^WL_FIXES_DSO=/opt/mmga/wayland-1.26.0/lib/libwayland-client.so.0$' "$work/loader.txt" || die 'loader resolved Wayland outside managed prefix'
[[ $(readlink -f "$root/opt/mmga/wayland-1.26.0/lib/libwayland-client.so.0") == "$root/opt/mmga/wayland-1.26.0/lib/libwayland-client.so.0.26.0" ]] || die 'loader-time Wayland SONAME wrong'
chroot "$root" /usr/bin/env -i PATH=/usr/bin:/bin \
    /usr/bin/ldd /opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so >"$work/ldd.txt" 2>&1
cat "$work/ldd.txt"
grep -q '/root/MakeMaliGreatAgain\|/root/mmga-sessions' "$work/ldd.txt" && die 'runtime resolved an external build path' || true

log_msg "PASS: $artifact"
