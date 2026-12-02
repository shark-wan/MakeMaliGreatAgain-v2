#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

if [[ $# != 1 ]]; then
    printf 'usage: %s NEW_OUTPUT_DIRECTORY\n' "$0" >&2
    exit 64
fi
sdk=${ANDROID_SDK_ROOT:?set to an Android SDK with API 36 and build-tools 36.0.0}
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
out=$(realpath -m -- "$1")
android_jar=$sdk/platforms/android-36/android.jar
d8=$sdk/build-tools/36.0.0/d8
[[ -r $android_jar && -x $d8 ]] || {
    printf 'Missing Android API 36 android.jar or build-tools 36.0.0 d8\n' >&2
    exit 1
}

mkdir -- "$out"
mkdir -- "$out/java"
javac --release 8 -Xlint:all -Werror -classpath "$android_jar" -d "$out/java" \
    "$here/../probe/MediaCodecP010Probe.java" "$here/../probe/P010Frame.java"
"$d8" --lib "$android_jar" --min-api 31 --output "$out/media-codec-p010-probe.jar" \
    "$out/java/org/mmga/codec/"*.class
(
    cd -- "$out"
    sha256sum media-codec-p010-probe.jar > SHA256SUMS
    cat SHA256SUMS
)
