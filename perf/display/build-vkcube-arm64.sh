#!/usr/bin/env bash
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
tools_revision=d643b80d6ba8c191bc289fdda52867c3bb3c190b
headers_revision=9a0f3099c8a9607a7c0f3127d8abfdc19a93e8c5

if [[ $# -ne 3 ]]; then
    printf 'Usage: %s VULKAN_TOOLS VULKAN_HEADERS NEW_OUTPUT_DIRECTORY\n' "$0" >&2
    exit 2
fi
tools=$(realpath "$1")
headers=$(realpath "$2")
out=$(realpath -m "$3")
: "${ANDROID_NDK_HOME:?set to an unpacked Android NDK r27d}"
: "${ANDROID_SDK_ROOT:?set to an Android SDK with API 36 and build-tools 36.0.0}"
: "${WAYLAND_PREFIX:?set to a Wayland development prefix with headers and protocol XML}"
: "${MMGA_VKCUBE_KEYSTORE:?set to the test APK signing keystore}"
: "${MMGA_VKCUBE_KEYSTORE_PASS:?export the test APK keystore password}"

for checkout in "$tools" "$headers"; do
    expected=$tools_revision
    [[ "$checkout" != "$headers" ]] || expected=$headers_revision
    if [[ $(git -C "$checkout" rev-parse HEAD) != "$expected" ]] ||
       [[ -n $(git -C "$checkout" status --porcelain --untracked-files=all) ]]; then
        printf 'Expected a clean checkout of %s at %s\n' "$checkout" "$expected" >&2
        exit 1
    fi
done
if ! rg -qx 'Pkg\.Revision = 27\.3\.13750724' "$ANDROID_NDK_HOME/source.properties"; then
    printf 'Expected Android NDK r27d (27.3.13750724)\n' >&2
    exit 1
fi

scanner=${WAYLAND_SCANNER:-wayland-scanner}
protocols=${WAYLAND_PROTOCOLS_DIR:-/usr/share/wayland-protocols}
ndk_bin=$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin
glue=$ANDROID_NDK_HOME/sources/android/native_app_glue
sdk_bin=$ANDROID_SDK_ROOT/build-tools/36.0.0
android_jar=$ANDROID_SDK_ROOT/platforms/android-36/android.jar
apk_lib=$out/apk/lib/arm64-v8a
mkdir -- "$out"
mkdir -p -- "$apk_lib" "$out/protocol" "$out/java"
cp -R -- "$tools/cube" "$out/cube"
patch -d "$out" -p1 --fuzz=0 < "$here/vkcube-display-probe.patch"

wayland_xml=$WAYLAND_PREFIX/share/wayland/wayland.xml
shell_xml=$protocols/stable/xdg-shell/xdg-shell.xml
decoration_xml=$protocols/unstable/xdg-decoration/xdg-decoration-unstable-v1.xml
"$scanner" private-code "$wayland_xml" "$out/protocol/wayland-client.c"
"$scanner" private-code "$shell_xml" "$out/protocol/xdg-shell-code.c"
"$scanner" client-header "$shell_xml" "$out/protocol/xdg-shell-client-header.h"
"$scanner" private-code "$decoration_xml" "$out/protocol/xdg-decoration-code.c"
"$scanner" client-header "$decoration_xml" "$out/protocol/xdg-decoration-client-header.h"

${DEBIAN_CC:-aarch64-linux-gnu-gcc} -std=gnu99 -O2 -DVK_USE_PLATFORM_WAYLAND_KHR \
    -I"$headers/include" -I"$WAYLAND_PREFIX/include" -I"$out/protocol" \
    "$out/cube/cube.c" "$out/protocol/"*.c -o "$out/vkcube-debian-arm64" -ldl -lm -pthread

android_cc=$ndk_bin/aarch64-linux-android31-clang
android_cxx=$ndk_bin/aarch64-linux-android31-clang++
android_includes=(-I"$headers/include" -I"$glue" -I"$out/cube/android")
"$android_cc" -std=gnu99 -O2 -fPIC -DVK_USE_PLATFORM_ANDROID_KHR \
    "${android_includes[@]}" -c "$out/cube/cube.c" -o "$out/android-cube.o"
"$android_cc" -std=gnu99 -O2 -fPIC -c "$glue/android_native_app_glue.c" -o "$out/android-glue.o"
"$android_cxx" -std=c++17 -O2 -fPIC "${android_includes[@]}" \
    -c "$out/cube/android/android_util.cpp" -o "$out/android-util.o"
"$android_cxx" -shared -static-libstdc++ -Wl,-z,defs,-z,max-page-size=16384 \
    "$out/android-cube.o" "$out/android-glue.o" "$out/android-util.o" \
    -o "$apk_lib/libVkCube.so" -llog -landroid -lnativewindow -ldl -lm

javac --release 8 -classpath "$android_jar" -d "$out/java" "$here/DisplayProbeActivity.java"
"$sdk_bin/d8" --lib "$android_jar" --min-api 31 --output "$out/apk" \
    "$out/java/org/mmga/displayprobe/DisplayProbeActivity.class"
"$sdk_bin/aapt2" link -I "$android_jar" \
    --manifest "$here/AndroidManifest.xml" -o "$out/apk/unsigned.apk"
(
    cd -- "$out/apk"
    zip -q0 unsigned.apk classes.dex lib/arm64-v8a/libVkCube.so
)
"$sdk_bin/zipalign" -P 16 -f 4 "$out/apk/unsigned.apk" "$out/apk/aligned.apk"
"$sdk_bin/apksigner" sign --ks "$MMGA_VKCUBE_KEYSTORE" \
    --ks-pass env:MMGA_VKCUBE_KEYSTORE_PASS --out "$out/vkcube-android-arm64.apk" "$out/apk/aligned.apk"
"$sdk_bin/apksigner" verify "$out/vkcube-android-arm64.apk"
"$sdk_bin/zipalign" -c -P 16 4 "$out/vkcube-android-arm64.apk"
(
    cd -- "$out"
    sha256sum vkcube-debian-arm64 vkcube-android-arm64.apk cube/cube.vert.inc cube/cube.frag.inc
)
