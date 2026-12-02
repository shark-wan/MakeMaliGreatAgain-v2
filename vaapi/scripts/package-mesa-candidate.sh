#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"

if [[ $# -ne 3 ]]; then
    printf 'usage: %s VA_BUILD_DIR MESA_SOURCE NEW_OUTPUT.deb\n' "$0" >&2
    exit 2
fi

build=$(cd "$1" && pwd)
mesa=$(cd "$2" && pwd)
out=$3
vaapi=$(vaapi_repo_root)/vaapi
export VAAPI_SOURCES_LOCK=$vaapi/sources.lock
revision=${VAAPI_DEB_REVISION:-1}
driver=dri/libgallium_drv_video.so
shim=libtva_drm_shim_wayland.so
stage=usr/lib/aarch64-linux-gnu
install_dir=/usr/lib/aarch64-linux-gnu/mmga-vaapi

fail() { printf 'package-mesa-candidate: %s\n' "$*" >&2; exit 1; }

[[ $out == *.deb && ! -e $out && ! -L $out ]] || fail 'supply a new .deb output path'
[[ $revision =~ ^[1-9][0-9]*$ ]] || fail 'VAAPI_DEB_REVISION must be a positive integer'
commit=$(lock_value mesa_candidate_commit)
[[ $(git -C "$mesa" rev-parse HEAD) == "$commit" ]] || fail 'wrong Mesa source revision'
[[ $(readlink "$build/stage/$stage/dri/termuxva_drv_video.so") == libgallium_drv_video.so ]] ||
    fail 'wrong staged libva module symlink'

work=$(mktemp -d)
trap 'find "$work" -depth -delete' EXIT
docs=$work/usr/share/doc/mmga-vaapi
mkdir -p "$docs" "$work/DEBIAN"
for object in "$driver" "$shim"; do
    dso=$build/stage/$stage/$object
    elf=$(readelf -h "$dso")
    grep -Eq 'Machine:[[:space:]]+AArch64' <<<"$elf" &&
        grep -Eq 'Type:[[:space:]]+DYN' <<<"$elf" || fail "expected an AArch64 DSO: $dso"
    dynamic=$(readelf -d "$dso")
    if grep -Eq '\((RPATH|RUNPATH)\)|NEEDED.*\[(libvulkan|libEGL|libgbm|libgallium)' <<<"$dynamic"; then
        fail "unexpected graphics dependency or library search path: $dso"
    fi
    grep -Fq "Library soname: [${object##*/}]" <<<"$dynamic" || fail "wrong SONAME: $dso"
    install -D -m 0644 "$dso" "$work$install_dir/$object"
done
check_symbol() {
    local symbols
    symbols=$(nm -D --defined-only "$work$install_dir/$1")
    grep -Eq "[[:space:]]$2(@|$)" <<<"$symbols" || fail "missing $2 in $1"
}
check_symbol "$driver" "$(lock_value debian_bridge_va_init)"
check_symbol "$shim" drmGetVersion
(
    cd "$work"
    sha256sum ".$install_dir/$driver" ".$install_dir/$shim"
) | sed "s|  .$install_dir/|  $stage/|" | cmp -s - "$build/sha256sums" ||
    fail 'staged DSOs differ from the cross-build checksums'
ln -s libgallium_drv_video.so "$work$install_dir/dri/termuxva_drv_video.so"
install -D -m 0755 "$vaapi/scripts/mmga-vaapi" "$work/usr/bin/mmga-vaapi"
install -m 0644 "$VAAPI_SOURCES_LOCK" "$docs/sources.lock"
git -C "$mesa" show "$commit:docs/license.rst" > "$docs/copyright"
git -C "$mesa" archive "$commit" licenses | tar -xf - -C "$docs"
sha256sum "$work$install_dir/$driver" "$work$install_dir/$shim" |
    sed "s|  $work/|  /|" > "$docs/runtime.sha256"
build_inputs=$build/build-inputs.txt
mapfile -t recorded < "$build_inputs"
[[ ${recorded[0]:-} == "mesa_commit=$commit" ]] || fail 'build manifest source mismatch'
patches=(mesa-termux-va-link-swrast.patch mesa-termux-va-isolate-softpipe.patch
         mesa-termux-va-copy-plane-stride.patch)
case ${recorded[1]:-} in
    linear_prime2=0) ;;
    linear_prime2=1) patches+=(mesa-termux-va-linear-prime2-experiment.patch) ;;
    *) fail 'build manifest PRIME2 mode is missing'
esac
patch_start=2
if [[ ${recorded[patch_start]:-} == control_shm=1 ]]; then
    patches+=(mesa-termux-va-shm-on-control.patch)
    patch_start=$((patch_start + 1))
fi
if [[ ${recorded[patch_start]:-} == encoder_catalog=1 ]]; then
    patches+=(mesa-termux-va-encoder-catalog.patch)
    patch_start=$((patch_start + 1))
fi
if [[ ${recorded[patch_start]:-} == explicit_eos=1 ]]; then
    patches+=(mesa-termux-va-explicit-eos.patch)
    check_symbol "$driver" mmgaVaDecodeEndOfStreamV1
    patch_start=$((patch_start + 1))
fi
if [[ ${recorded[patch_start]:-} == decoder_timing=1 ]]; then
    patches+=(mesa-termux-va-decoder-timing.patch)
    ((patch_start += 1))
fi
if [[ ${recorded[patch_start]:-} == avc_surface_eos=1 ]]; then
    [[ " ${patches[*]} " == *' mesa-termux-va-explicit-eos.patch '* ]] ||
        fail 'AVC surface EOS requires the explicit EOS base'
    patches+=(mesa-termux-va-av1-reject-high-bit-depth.patch mesa-termux-va-avc-surface-eos.patch)
    check_symbol "$driver" mmgaVaDecodeSurfaceEndOfStreamV1
    ((patch_start += 1))
elif [[ ${recorded[patch_start]:-} == hevc_p010=1 ||
        ${recorded[-1]} == *'  mesa-termux-va-av1-reject-high-bit-depth.patch' ]]; then
    # Older builds predate the mandatory AV1 transport guard.
    patches+=(mesa-termux-va-av1-reject-high-bit-depth.patch)
fi
if [[ ${recorded[patch_start]:-} == hevc_p010=1 ]]; then
    [[ ${recorded[1]} == linear_prime2=1 && ${recorded[2]} == control_shm=1 &&
       ${recorded[3]} == encoder_catalog=1 && ${recorded[4]} == explicit_eos=1 &&
       ${recorded[5]} == decoder_timing=1 ]] || fail 'HEVC P010 candidate base patches are missing'
    patches+=(mesa-termux-va-hevc-p010.patch)
    ((patch_start += 1))
fi
cmp -s <(printf '%s\n' "${recorded[@]:patch_start}") \
    <(cd "$vaapi/patches" && sha256sum "${patches[@]}") || fail 'build manifest patch mismatch'
install -m 0644 "$build_inputs" "$docs/build-inputs.txt"
find "$work" -type d -exec chmod 0755 {} +
find "$docs" -type f -exec chmod 0644 {} +

source_date_epoch=$(git -C "$mesa" show -s --format=%ct "$commit")
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-$source_date_epoch}
cat > "$work/DEBIAN/control" <<CONTROL
Package: mmga-vaapi
Version: 27.0.0~devel+git${commit:0:7}-$revision
Architecture: arm64
Maintainer: MMGA VA-API track
Depends: libc6, libdrm2, libexpat1, libva2 (>= 2.22), libva-drm2
Description: Opt-in VA-API client bridge to Android MediaCodec for Mali
 Provides a private VA driver and a per-command loader so the graphics
 session retains its normal EGL, Vulkan and Mesa drivers.
CONTROL
(cd "$work" && find usr -type f -print0 | LC_ALL=C sort -z | xargs -0 md5sum) > "$work/DEBIAN/md5sums"
dpkg-deb --build --root-owner-group -Zzstd "$work" "$out"
