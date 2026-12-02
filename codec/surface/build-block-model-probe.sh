#!/usr/bin/env bash
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
if [[ $# != 1 ]]; then
    printf 'Usage: %s NEW_OUTPUT_DIRECTORY\n' "$0" >&2
    exit 2
fi
: "${ANDROID_SDK_ROOT:?set to an Android SDK with API 36 and build-tools 36.0.0}"
: "${ANDROID_NDK_HOME:?set to an unpacked Android NDK with ARM64 API 35}"
: "${MMGA_MAPPER_HEADERS_DIR:?set to the pinned AOSP mapper headers directory}"

out=$(realpath -m -- "$1")
android_jar=$ANDROID_SDK_ROOT/platforms/android-36/android.jar
d8=$ANDROID_SDK_ROOT/build-tools/36.0.0/d8
cc=$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android35-clang
for input in "$android_jar" "$d8" "$cc" \
    "$MMGA_MAPPER_HEADERS_DIR/android/hardware/graphics/mapper/IMapper.h" \
    "$MMGA_MAPPER_HEADERS_DIR/cutils/native_handle.h"; do
    if [[ ! -r $input ]]; then
        printf 'Missing build input: %s\n' "$input" >&2
        exit 1
    fi
done

mkdir -- "$out"
mkdir -- "$out/java"
javac --release 8 -Xlint:all -Werror -classpath "$android_jar" -d "$out/java" "$here/BlockModelProbe.java"
"$d8" --lib "$android_jar" --min-api 31 --output "$out/block-model-probe.jar" \
    "$out/java/org/mmga/codec/BlockModelProbe.class"
"$cc" -O2 -Wall -Wextra -Werror -std=c11 -fPIC -shared -fvisibility=hidden \
    -Wl,-z,defs,-z,max-page-size=16384 "$here/block-model-jni.c" \
    -o "$out/libmmga_block_model_probe.so" -landroid
"$cc" -O2 -Wall -Wextra -Werror -std=c11 \
    -isystem "$MMGA_MAPPER_HEADERS_DIR" -Wl,-z,defs,-z,max-page-size=16384 \
    "$here/block-model-mapper.c" "$here/block-model-yv12.c" "$here/mapper-metadata.c" \
    "$here/ab24-handoff.c" \
    -o "$out/block-model-mapper" -landroid -ldl
(
    cd -- "$out"
    sha256sum block-model-probe.jar libmmga_block_model_probe.so block-model-mapper
)
