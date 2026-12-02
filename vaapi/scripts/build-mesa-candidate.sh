#!/usr/bin/env bash
# Cross-build the isolated Termux:VA software-backend control on Kubuntu.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

if [[ $# -ne 3 ]]; then
    printf 'usage: %s MESA_SOURCE DEBIAN13_ARM64_SYSROOT NEW_OUTPUT_DIR\n' "$0" >&2
    exit 2
fi

src=$(cd "$1" && pwd)
sysroot=$(cd "$2" && pwd)
vaapi=$(vaapi_repo_root)/vaapi
export VAAPI_SOURCES_LOCK=$vaapi/sources.lock
mesa_commit=$(lock_value mesa_candidate_commit)
if [[ $(git -C "$src" rev-parse --show-toplevel) != "$src" ||
      $(git -C "$src" rev-parse HEAD) != "$mesa_commit" ||
      -n $(git -C "$src" status --porcelain --untracked-files=normal) ]]; then
    printf 'use a clean Mesa checkout at %s\n' "$mesa_commit" >&2
    exit 1
fi

protocol=$src/src/gallium/frontends/va/tva_protocol.h
if [[ $(sha256_file "$protocol") != "$(lock_value protocol_source_sha256)" ]]; then
    printf 'Termux:VA protocol header does not match the locked daemon\n' >&2
    exit 1
fi

cc=$(command -v "${MMGA_VA_CLANG:-clang-17}")
cxx=$(command -v "${MMGA_VA_CLANGXX:-clang++-17}")
ar=$(command -v aarch64-linux-gnu-ar)
pkgconf=$(command -v pkg-config)
scanner=$(command -v wayland-scanner)
# Meson machine files use single-quoted strings.
for path in "$sysroot" "$cc" "$cxx" "$ar" "$pkgconf" "$scanner"; do
    if [[ $path == *"'"* || $path == *$'\n'* ]]; then
        printf 'unsupported path in Meson machine file: %s\n' "$path" >&2
        exit 1
    fi
done

linear_prime2=${MMGA_VA_LINEAR_PRIME2:-0}
case $linear_prime2 in
    0|1) ;;
    *) printf 'MMGA_VA_LINEAR_PRIME2 must be 0 or 1\n' >&2; exit 2 ;;
esac

control_shm=${MMGA_VA_SHM_ON_CONTROL:-0}
case $control_shm in
    0|1) ;;
    *) printf 'MMGA_VA_SHM_ON_CONTROL must be 0 or 1\n' >&2; exit 2 ;;
esac
decoder_timing=${MMGA_VA_DECODER_TIMING:-0}
case $decoder_timing in
    0|1) ;;
    *) printf 'MMGA_VA_DECODER_TIMING must be 0 or 1\n' >&2; exit 2 ;;
esac

encoder_catalog=${MMGA_VA_ENCODER_CATALOG:-0}
case $encoder_catalog in
    0|1) ;;
    *) printf 'MMGA_VA_ENCODER_CATALOG must be 0 or 1\n' >&2; exit 2 ;;
esac

explicit_eos=${MMGA_VA_EXPLICIT_EOS:-0}
case $explicit_eos in
    0|1) ;;
    *) printf 'MMGA_VA_EXPLICIT_EOS must be 0 or 1\n' >&2; exit 2 ;;
esac

avc_surface_eos=${MMGA_VA_AVC_SURFACE_EOS:-0}
case $avc_surface_eos in
    0|1) ;;
    *) printf 'MMGA_VA_AVC_SURFACE_EOS must be 0 or 1\n' >&2; exit 2 ;;
esac
if [[ $avc_surface_eos == 1 && $explicit_eos != 1 ]]; then
    printf 'MMGA_VA_AVC_SURFACE_EOS requires MMGA_VA_EXPLICIT_EOS=1\n' >&2
    exit 2
fi

hevc_p010=${MMGA_VA_HEVC_P010:-0}
case $hevc_p010 in
    0|1) ;;
    *) printf 'MMGA_VA_HEVC_P010 must be 0 or 1\n' >&2; exit 2 ;;
esac
if [[ $hevc_p010 == 1 && $linear_prime2$control_shm$encoder_catalog$explicit_eos$decoder_timing != 11111 ]]; then
    printf 'MMGA_VA_HEVC_P010 requires the linear PRIME2, control SHM, encoder catalog, explicit EOS and decoder timing patches\n' >&2
    exit 2
fi

av1_grain_guard=${MMGA_VA_AV1_GRAIN_GUARD:-0}
case $av1_grain_guard in
    0|1) ;;
    *) printf 'MMGA_VA_AV1_GRAIN_GUARD must be 0 or 1\n' >&2; exit 2 ;;
esac
av1_grain_output=${MMGA_VA_AV1_GRAIN_OUTPUT:-0}
case $av1_grain_output in
    0|1) ;;
    *) printf 'MMGA_VA_AV1_GRAIN_OUTPUT must be 0 or 1\n' >&2; exit 2 ;;
esac
if [[ $av1_grain_guard == 1 && $av1_grain_output == 1 ]]; then
    printf 'enable only one of MMGA_VA_AV1_GRAIN_GUARD and MMGA_VA_AV1_GRAIN_OUTPUT\n' >&2
    exit 2
fi

mkdir -- "$3"
out=$(cd "$3" && pwd)
work=$out/mesa-source
mkdir "$work"
git -C "$src" archive "$mesa_commit" | tar -xf - -C "$work"
patch --batch --forward -d "$work" -p1 < "$vaapi/patches/mesa-termux-va-link-swrast.patch"
patch --batch --forward -d "$work" -p1 < "$vaapi/patches/mesa-termux-va-isolate-softpipe.patch"
patch --batch --forward -d "$work" -p1 < "$vaapi/patches/mesa-termux-va-copy-plane-stride.patch"
patches=(mesa-termux-va-link-swrast.patch mesa-termux-va-isolate-softpipe.patch
         mesa-termux-va-copy-plane-stride.patch)
if [[ $linear_prime2 == 1 ]]; then
    patch --batch --forward -d "$work" -p1 < "$vaapi/patches/mesa-termux-va-linear-prime2-experiment.patch"
    patches+=(mesa-termux-va-linear-prime2-experiment.patch)
fi
if [[ $control_shm == 1 ]]; then
    patch --batch --forward -d "$work" -p1 < "$vaapi/patches/mesa-termux-va-shm-on-control.patch"
    patches+=(mesa-termux-va-shm-on-control.patch)
fi
if [[ $encoder_catalog == 1 ]]; then
    patch --batch --forward -d "$work" -p1 < "$vaapi/patches/mesa-termux-va-encoder-catalog.patch"
    patches+=(mesa-termux-va-encoder-catalog.patch)
fi
if [[ $explicit_eos == 1 ]]; then
    patch --batch --forward -d "$work" -p1 < "$vaapi/patches/mesa-termux-va-explicit-eos.patch"
    patches+=(mesa-termux-va-explicit-eos.patch)
fi
if [[ $decoder_timing == 1 ]]; then
    patch --batch --forward -d "$work" -p1 < "$vaapi/patches/mesa-termux-va-decoder-timing.patch"
    patches+=(mesa-termux-va-decoder-timing.patch)
fi
patch --batch --forward -d "$work" -p1 < "$vaapi/patches/mesa-termux-va-av1-reject-high-bit-depth.patch"
patches+=(mesa-termux-va-av1-reject-high-bit-depth.patch)
if [[ $av1_grain_guard == 1 ]]; then
    patch --batch --forward -d "$work" -p1 < "$vaapi/patches/mesa-termux-va-av1-reject-film-grain.patch"
    patches+=(mesa-termux-va-av1-reject-film-grain.patch)
fi
if [[ $avc_surface_eos == 1 ]]; then
    patch --batch --forward -d "$work" -p1 < "$vaapi/patches/mesa-termux-va-avc-surface-eos.patch"
    patches+=(mesa-termux-va-avc-surface-eos.patch)
fi
if [[ $hevc_p010 == 1 ]]; then
    patch --batch --forward -d "$work" -p1 < "$vaapi/patches/mesa-termux-va-hevc-p010.patch"
    patches+=(mesa-termux-va-hevc-p010.patch)
fi
if [[ $av1_grain_output == 1 ]]; then
    patch --batch --forward -d "$work" -p1 < "$vaapi/patches/mesa-termux-va-av1-film-grain-output.patch"
    patches+=(mesa-termux-va-av1-film-grain-output.patch)
fi
{
    printf 'mesa_commit=%s\nlinear_prime2=%s\n' "$mesa_commit" "$linear_prime2"
    if [[ $control_shm == 1 ]]; then printf 'control_shm=1\n'; fi
    if [[ $encoder_catalog == 1 ]]; then printf 'encoder_catalog=1\n'; fi
    if [[ $explicit_eos == 1 ]]; then printf 'explicit_eos=1\n'; fi
    if [[ $decoder_timing == 1 ]]; then printf 'decoder_timing=1\n'; fi
    if [[ $avc_surface_eos == 1 ]]; then printf 'avc_surface_eos=1\n'; fi
    if [[ $hevc_p010 == 1 ]]; then printf 'hevc_p010=1\n'; fi
    if [[ $av1_grain_guard == 1 ]]; then printf 'av1_grain_guard=1\n'; fi
    if [[ $av1_grain_output == 1 ]]; then printf 'av1_grain_output=1\n'; fi
    cd "$vaapi/patches"
    sha256sum "${patches[@]}"
} > "$out/build-inputs.txt"
export MESA_GIT_SHA1_OVERRIDE=$mesa_commit
cat > "$out/native.ini" <<MACHINE
[binaries]
c = '$cc'
cpp = '$cxx'
wayland-scanner = '$scanner'
MACHINE
cat > "$out/debian13-arm64.ini" <<MACHINE
[binaries]
c = ['$cc', '--target=aarch64-linux-gnu', '--sysroot=$sysroot', '--gcc-toolchain=$sysroot/usr']
cpp = ['$cxx', '--target=aarch64-linux-gnu', '--sysroot=$sysroot', '--gcc-toolchain=$sysroot/usr']
ar = '$ar'
pkg-config = '$pkgconf'
wayland-scanner = '$scanner'

[host_machine]
system = 'linux'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'

[properties]
sys_root = '$sysroot'
pkg_config_libdir = ['$sysroot/usr/lib/aarch64-linux-gnu/pkgconfig', '$sysroot/usr/share/pkgconfig']
MACHINE

meson setup "$out/mesa-build" "$work" --native-file "$out/native.ini" \
    --cross-file "$out/debian13-arm64.ini" --prefix /usr --libdir lib/aarch64-linux-gnu \
    --buildtype release --wrap-mode nodownload \
    -Dgallium-drivers=softpipe -Dllvm=disabled -Dvulkan-drivers= \
    -Dplatforms=wayland -Degl=disabled -Dopengl=false -Dglx=disabled -Dgbm=disabled \
    -Dgallium-va=enabled -Dtermux-va-bridge=enabled -Dtermux-va-wayland-shim=enabled \
    -Dvideo-codecs=all
meson compile -C "$out/mesa-build" -j "${JOBS:-8}"

lib=$out/stage/usr/lib/aarch64-linux-gnu
install -D -m 0755 "$out/mesa-build/src/gallium/targets/va/libgallium_drv_video.so" \
    "$lib/dri/libgallium_drv_video.so"
install -D -m 0755 "$out/mesa-build/src/termux-va/libtva_drm_shim_wayland.so" \
    "$lib/libtva_drm_shim_wayland.so"
ln -s libgallium_drv_video.so "$lib/dri/termuxva_drv_video.so"

(
    cd "$out/stage"
    sha256sum usr/lib/aarch64-linux-gnu/dri/libgallium_drv_video.so \
        usr/lib/aarch64-linux-gnu/libtva_drm_shim_wayland.so
) | tee "$out/sha256sums"
