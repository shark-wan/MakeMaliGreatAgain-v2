#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 1 ]]; then
    printf 'Usage: %s NEW_OUTPUT_DIRECTORY\n' "$0" >&2
    exit 2
fi
: "${ANDROID_SDK_ROOT:?set to an SDK with API 36 and build-tools 36.0.0}"
: "${WAYLAND_PREFIX:?set to an ARM64 Wayland development prefix}"
: "${DEBIAN_LIB_DIR:?set to the candidate rootfs ARM64 library directory}"
: "${MMGA_INPUT_KEYSTORE:?set to the test APK signing keystore}"
: "${MMGA_INPUT_KEYSTORE_PASS:?export the test APK keystore password}"

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
out=$(realpath -m -- "$1")
android_jar=$ANDROID_SDK_ROOT/platforms/android-36/android.jar
sdk_bin=$ANDROID_SDK_ROOT/build-tools/36.0.0
protocols=${WAYLAND_PROTOCOLS_DIR:-/usr/share/wayland-protocols}
mkdir -- "$out"
mkdir -- "$out/protocol" "$out/classes" "$out/apk"

for protocol in presentation-time/presentation-time viewporter/viewporter xdg-shell/xdg-shell; do
    name=${protocol#*/}
    "${WAYLAND_SCANNER:-wayland-scanner}" client-header "$protocols/stable/$protocol.xml" \
        "$out/protocol/$name.h"
    "${WAYLAND_SCANNER:-wayland-scanner}" private-code "$protocols/stable/$protocol.xml" \
        "$out/protocol/$name.c"
done

"${DEBIAN_CC:-aarch64-linux-gnu-gcc}" -std=gnu11 -O2 -Wall -Wextra -Werror \
    -I"$WAYLAND_PREFIX/include" -I"$out/protocol" -L"$WAYLAND_PREFIX/lib" \
    -Wl,-rpath-link,"$DEBIAN_LIB_DIR" \
    "$here/touch-wayland.c" "$out/protocol/"*.c -lwayland-client -o "$out/touch-wayland"

javac --release 8 -classpath "$android_jar" -d "$out/classes" \
    "$here/InjectTap.java" "$here/InputProbeActivity.java"
"$sdk_bin/d8" --lib "$android_jar" --min-api 31 --output "$out/inject-tap.jar" \
    "$out/classes/org/mmga/inputprobe/InjectTap.class"
"$sdk_bin/d8" --lib "$android_jar" --min-api 31 --output "$out/apk" \
    "$out/classes/org/mmga/inputprobe/InputProbeActivity.class"
"$sdk_bin/aapt2" link -I "$android_jar" --manifest "$here/AndroidManifest.xml" -o "$out/apk/unsigned.apk"
(cd -- "$out/apk" && zip -q0 unsigned.apk classes.dex)
"$sdk_bin/zipalign" -f 4 "$out/apk/unsigned.apk" "$out/apk/aligned.apk"
"$sdk_bin/apksigner" sign --ks "$MMGA_INPUT_KEYSTORE" --ks-pass env:MMGA_INPUT_KEYSTORE_PASS \
    --out "$out/input-probe.apk" "$out/apk/aligned.apk"
"$sdk_bin/apksigner" verify "$out/input-probe.apk"
(cd -- "$out" && sha256sum touch-wayland inject-tap.jar input-probe.apk > SHA256SUMS)
