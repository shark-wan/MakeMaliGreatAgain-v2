#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
if [[ $# != 3 ]]; then
    printf 'usage: %s UBUNTU_FFMPEG_ORIG_TAR_XZ ARM64_SYSROOT NEW_OUTPUT_DIR\n' "$0" >&2
    exit 2
fi
archive=$(realpath -e -- "$1")
sysroot=$(realpath -e -- "$2")
source_hash=05ee0b03119b45c0bdb4df654b96802e909e0a752f72e4fe3794f487229e5a41
printf '%s  %s\n' "$source_hash" "$archive" | sha256sum --check --strict
mkdir -- "$3"
out=$(realpath -e -- "$3")
src=$out/ffmpeg-8.0.1
cross=$out/cross
pkgconfig=$out/pkgconfig
lib=$sysroot/usr/lib/aarch64-linux-gnu
include=$sysroot/usr/include
cc=aarch64-linux-gnu-gcc
patch_file=$root/vaapi/tests/ffmpeg-8.0.1-vaapi-explicit-eos.patch

tar -xf "$archive" -C "$out"
patch --batch --forward -d "$src" -p1 < "$patch_file"
mkdir -- "$cross" "$pkgconfig"
version=$(awk '/^#define VA_VERSION_S / {gsub(/"/, "", $3); print $3}' "$include/va/va_version.h")
test -n "$version"
for library in va va-drm; do
    cat > "$pkgconfig/lib$library.pc" <<EOF
libdir=$lib
includedir=$include

Name: lib$library
Description: ARM64 VA-API library from the selected sysroot
Version: $version
Libs: -L\${libdir} -l$library
Cflags: -isystem \${includedir}
EOF
done

(
    cd -- "$cross"
    PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR="$pkgconfig" "$src/configure" \
        --arch=aarch64 --target-os=linux --enable-cross-compile --cross-prefix=aarch64-linux-gnu- \
        --host-cc="${MMGA_HOST_CC:-clang-17}" \
        --disable-doc --disable-debug --disable-everything --disable-autodetect \
        --enable-vaapi --enable-ffmpeg --enable-protocol=file --enable-demuxer=hevc,matroska,mov,av1,ivf \
        --enable-decoder=hevc,av1,h264,vp9 --enable-parser=hevc,h264,av1,vp9 \
        --enable-hwaccel=hevc_vaapi,av1_vaapi,h264_vaapi,vp9_vaapi \
        --enable-muxer=rawvideo,framemd5 --enable-encoder=rawvideo --enable-filter=hwdownload,format \
        --pkg-config=pkg-config --extra-ldflags="-Wl,-rpath-link,$lib" > "$out/configure.log"
    if ! grep -Fxq '#define HAVE_VAAPI_DRM 1' config.h; then
        printf 'VA-API DRM failed its toolchain probe. See %s.\n' "$cross/ffbuild/config.log" >&2
        exit 1
    fi
    make -j "${MMGA_BUILD_JOBS:-$(nproc)}" ffmpeg > "$out/build.log" 2>&1
)

"$cc" -std=c11 -O2 -Wall -Wextra -Werror -I "$src" -I "$cross" \
    "$root/vaapi/tests/probe-decode-eof.c" "$cross/libavformat/libavformat.a" \
    "$cross/libavcodec/libavcodec.a" "$cross/libavutil/libavutil.a" \
    -Wl,-rpath-link,"$lib" -L "$lib" -lva -lva-drm -lm -pthread -o "$out/probe-decode-eof"
sha256sum -- "$archive" "$patch_file" "$cross/ffmpeg" "$out/probe-decode-eof" > "$out/build.sha256"
printf '%s\n' "$cross/ffmpeg" "$out/probe-decode-eof"
