#!/usr/bin/env bash
set -euo pipefail

panel=false
if [[ ${1:-} == --droidspaces-panel ]]; then
    panel=true
    shift
fi
if [[ $# != 2 ]]; then
    printf 'Usage: %s [--droidspaces-panel] ANLAND_SOURCE OUT_DIR\n' "$0" >&2
    exit 2
fi

: "${ANDROID_SDK_ROOT:?set Android SDK root with API 36 and build-tools 36.0.0}"
: "${ANDROID_NDK_HOME:?set Android NDK directory}"
: "${ANDROID_CMAKE_HOME:?set CMake directory containing bin/cmake and bin/ninja}"

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source=$(realpath -e "$1")
mkdir -p "$2"
out=$(realpath "$2")
sdk=$(realpath -e "$ANDROID_SDK_ROOT")
ndk=$(realpath -e "$ANDROID_NDK_HOME")
cmake=$(realpath -e "$ANDROID_CMAKE_HOME")
build_tools=$sdk/build-tools/36.0.0
keystore=${ANDROID_DEBUG_KEYSTORE:-$HOME/.android/debug.keystore}
agp_version=${ANLAND_AGP_VERSION:-8.10.1}
pin=715e8e08c246d0f1808a39c3d2d27e53d9ea8a30
package=com.anland.consumer.mmga.depth
apk_name=anland-5.24-buffer-depth.apk
if "$panel"; then
    package=com.anland.consumer
    apk_name=anland-5.24-mmga-panel.apk
fi
apk=$out/$apk_name

for required in "$cmake/bin/cmake" "$cmake/bin/ninja" "$build_tools/zipalign" \
        "$build_tools/apksigner" "$build_tools/aapt2" "$keystore"; do
    if [[ ! -r $required ]]; then
        printf 'Missing build input %s\n' "$required" >&2
        exit 1
    fi
done

ndk_version=$(awk -F ' = ' '$1 == "Pkg.Revision" { print $2 }' "$ndk/source.properties")
cmake_version=$("$cmake/bin/cmake" --version | awk 'NR == 1 { print $3 }')
for version in "$ndk_version" "$cmake_version" "$agp_version"; do
    if [[ ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        printf 'Unsupported tool version %s\n' "$version" >&2
        exit 1
    fi
done

work=$(mktemp -d "$out/work.XXXXXXXX")
printf 'Anland build workspace %s\n' "$work"
mkdir "$work/anland"
if [[ -e $source/.git ]]; then
    git -C "$source" archive "$pin" | tar -x -C "$work/anland"
else
    cp -a "$source/." "$work/anland/"
fi

for patch_file in 0001-consumer-select-pixel-dmabuf.patch 0003-consumer-buffer-depth-probe.patch; do
    patch --batch --forward --fuzz=0 -p1 -d "$work/anland" -i "$repo/patches/anland/$patch_file"
done

project=$work/anland/consumers/anland_v5/android_consumer
if "$panel"; then
    app_source=$project/app/src/main
    main_activity=$app_source/java/com/anland/consumer/MainActivity.java
    secondary_activity=$app_source/java/com/anland/consumer/SecondaryActivity.java
    sed -i -e 's/applicationId "com\.anland\.consumer\.mmga\.depth"/applicationId "com.anland.consumer"/' \
        -e 's/versionCode 1$/versionCode 447/' \
        -e 's/5\.24-715e8e0-mmga-depth/5.24-715e8e0-mmga-panel/' "$project/app/build.gradle"
    sed -i 's/android:targetPackage="com\.anland\.consumer\.mmga\.depth"/android:targetPackage="com.anland.consumer"/' \
        "$app_source/res/xml/shortcuts.xml"
    sed -i -e 's/int bufferExtra = 2;/int bufferExtra = 1;/' \
        -e 's/getIntExtra(EXTRA_BUFFER_DEPTH, 2)/getIntExtra(EXTRA_BUFFER_DEPTH, bufferExtra)/' "$main_activity"
    grep -Fq 'int bufferExtra = 1;' "$main_activity"
    grep -Fq 'getIntExtra(EXTRA_BUFFER_DEPTH, bufferExtra)' "$main_activity"
    grep -Fq 'class SecondaryActivity extends MainActivity' "$secondary_activity"
fi

printf 'sdk.dir=%s\ncmake.dir=%s\n' "$sdk" "$cmake" > "$project/local.properties"
sed -i "s/version '8\.7\.0'/version '$agp_version'/" "$project/build.gradle"
sed -i '/compileSdk 36/a\    buildToolsVersion "36.0.0"' "$project/app/build.gradle"
sed -i "s/ndkVersion \"29\.0\.13113456\"/ndkVersion \"$ndk_version\"\n    ndkPath System.getenv(\"ANDROID_NDK_HOME\")/" \
    "$project/app/build.gradle"
sed -i "/path \"src\/main\/jni\/CMakeLists.txt\"/a\            version \"$cmake_version\"" \
    "$project/app/build.gradle"

export ANDROID_HOME=$sdk ANDROID_SDK_ROOT=$sdk ANDROID_NDK_HOME=$ndk
export CMAKE_POLICY_VERSION_MINIMUM=${CMAKE_POLICY_VERSION_MINIMUM:-3.5}
(
    cd "$project"
    # Release lint needs a separate artifact outside the cached build toolchain.
    ./gradlew --offline --no-daemon :app:assemblePlainRelease -x :app:lintVitalPlainRelease
) 2>&1 | tee "$out/gradle.log"

unsigned=$project/app/build/outputs/apk/plain/release/app-plain-release-unsigned.apk
aligned=$work/aligned.apk
signed=$work/$apk_name
"$build_tools/zipalign" -P 16 -f 4 "$unsigned" "$aligned"
"$build_tools/apksigner" sign --ks "$keystore" --ks-key-alias androiddebugkey \
    --ks-pass pass:android --key-pass pass:android --out "$signed" "$aligned"
"$build_tools/apksigner" verify --verbose --print-certs "$signed" > "$out/signature.txt"
"$build_tools/zipalign" -c -P 16 4 "$signed"
"$build_tools/aapt2" dump badging "$signed" > "$out/badging.txt"
grep -F "package: name='$package' versionCode=" "$out/badging.txt"
if "$panel"; then
    "$build_tools/aapt2" dump xmltree "$signed" --file AndroidManifest.xml > "$out/manifest.txt"
    awk '/E: activity / { secondary = 0 }
        /android:name.*="com\.anland\.consumer\.SecondaryActivity"/ { secondary = 1 }
        secondary && /android:exported.*=true/ { exported = 1 }
        END { exit !exported }' "$out/manifest.txt"
fi
mv -f "$signed" "$apk"
(cd "$out" && sha256sum "$(basename "$apk")" > SHA256SUMS)
printf 'Created %s\n' "$apk"
