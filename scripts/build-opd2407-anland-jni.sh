#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

if [[ $# != 3 ]]; then
    printf 'Usage: %s ANLAND_SOURCE_TAR STOCK_APK NEW_OUTPUT_DIR\n' "$0" >&2
    exit 2
fi
: "${ANDROID_SDK_ROOT:?set Android SDK root with API 36 and build-tools 36.0.0}"
: "${ANDROID_NDK_HOME:?set Android NDK r27d directory}"
: "${ANDROID_CMAKE_HOME:?set CMake directory containing bin/cmake and bin/ninja}"

archive=$(realpath -e -- "$1")
apk=$(realpath -e -- "$2")
output=$(realpath -m -- "$3")
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
sdk=$(realpath -e -- "$ANDROID_SDK_ROOT")
ndk=$(realpath -e -- "$ANDROID_NDK_HOME")
cmake=$(realpath -e -- "$ANDROID_CMAKE_HOME")
tools=$sdk/build-tools/36.0.0
llvm=$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin
commit=715e8e08c246d0f1808a39c3d2d27e53d9ea8a30
archive_sha=3f19ce2e5a9ac129e4a1bf972d9c20b09dbe3a5459b2ef5645d96cec583c5dce
apk_sha=b28078d39d93e7a24104c7cba2e97b2bfc0936ace622f44bb782f7b1eb525720
stock_sha=0cba99e4cc8475f310abdaf6b9353f360fe80fa585b3d186e2bfe81c5c11a1fa
patches=(
    "$repo/patches/anland/0001-consumer-select-pixel-dmabuf.patch"
    "$repo/patches/anland/0004-consumer-reduce-buffer-depth.patch"
    "$repo/patches/anland/0005-consumer-validate-buffer-fences.patch"
    "$repo/patches/anland/0006-consumer-overlap-frame-delivery.patch"
    "$repo/patches/anland/0007-consumer-prefetch-android-slot.patch"
)
library=libanland_consumer.so

if [[ -e $output || -L $output ]]; then
    printf 'Use a new output directory: %s\n' "$output" >&2
    exit 2
fi
ndk_version=$(awk -F ' = ' '$1 == "Pkg.Revision" { print $2 }' "$ndk/source.properties")
if [[ $ndk_version != 27.3.13750724 ]]; then
    printf 'Expected Android NDK r27d, got %s\n' "$ndk_version" >&2
    exit 2
fi
printf '%s  %s\n' "$archive_sha" "$archive" "$apk_sha" "$apk" | sha256sum --check --strict

work=$(mktemp -d)
trap 'find "$work" -depth -delete' EXIT
mkdir -- "$work/source" "$work/classes" "$work/result"
result=$work/result
tar -xzf "$archive" --strip-components=1 -C "$work/source"
for patch_file in "${patches[@]}"; do
    patch --batch --forward --fuzz=0 -p1 -d "$work/source" -i "$patch_file"
done
app=$work/source/consumers/anland_v5/android_consumer/app/src/main

"$tools/aapt2" dump xmltree "$apk" --file AndroidManifest.xml > "$work/manifest"
grep -F 'android:extractNativeLibs(0x010104ea)=true' "$work/manifest"
unzip -p "$apk" "lib/arm64-v8a/$library" > "$work/stock.so"
printf '%s  %s\n' "$stock_sha" "$work/stock.so" | sha256sum --check --strict
unzip -p "$apk" classes.dex > "$work/classes.dex"
"$tools/dexdump" "$work/classes.dex" |
    awk -F "'" '/Class descriptor/ { class = $2 }
        class ~ /^Lcom\/anland\/consumer\/(Native|CameraServices);$/ {
            if ($1 ~ /name +:/) method = $2
            if ($1 ~ /type +:/) descriptor = $2
            if ($1 ~ /access.*STATIC NATIVE/) {
                short_class = class
                sub(/^.*\//, "", short_class)
                sub(/;$/, "", short_class)
                print short_class "\t" method "\t" descriptor
            }
        }' | sort > "$result/jni.tsv"

"${JAVA_HOME:+$JAVA_HOME/bin/}javac" -encoding UTF-8 -classpath "$sdk/platforms/android-36/android.jar" \
    -d "$work/classes" "$app/java/com/anland/consumer/Native.java" \
    "$app/java/com/anland/consumer/CameraServices.java"
for class in Native CameraServices; do
    "${JAVA_HOME:+$JAVA_HOME/bin/}javap" -classpath "$work/classes" -s -p "com.anland.consumer.$class" |
        awk -v class="$class" '/ static native / {
            method = $0
            sub(/\(.*/, "", method)
            sub(/^.* /, "", method)
            getline
            print class "\t" method "\t" $2
        }'
done | sort > "$work/source-jni.tsv"
test "$(wc -l < "$result/jni.tsv")" -eq 25
diff -u -- "$result/jni.tsv" "$work/source-jni.tsv"

"$cmake/bin/cmake" -S "$app/jni" -B "$work/build" -G Ninja \
    -DCMAKE_MAKE_PROGRAM="$cmake/bin/ninja" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_FLAGS="-ffile-prefix-map=$work=." \
    -DCMAKE_TOOLCHAIN_FILE="$ndk/build/cmake/android.toolchain.cmake" \
    -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-30 -DANDROID_STL=c++_static \
    -DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON -DANLAND_TRACY=OFF
"$cmake/bin/cmake" --build "$work/build" --target anland_consumer
"$llvm/llvm-strip" --strip-unneeded -o "$result/$library" "$work/build/$library"

awk '{ print "Java_com_anland_consumer_" $1 "_" $2 }' "$result/jni.tsv" | sort > "$work/jni-symbols"
for elf in "$work/stock.so" "$result/$library"; do
    readelf --file-header "$elf" > "$work/header"
    grep -Eq '^ *Machine: +AArch64$' "$work/header"
    readelf --program-headers --wide "$elf" |
        awk '$1 == "LOAD" { found=1; if ($NF != "0x4000") exit 1 } END { if (!found) exit 1 }'
    readelf --dyn-syms --wide "$elf" |
        awk '$4 == "FUNC" && $5 == "GLOBAL" && $7 != "UND" && $8 ~ /^Java_/ { print $8 }' |
        sort > "$work/elf-jni"
    diff -u -- "$work/jni-symbols" "$work/elf-jni"
    readelf --dynamic "$elf" |
        awk '/\(NEEDED\)|\(SONAME\)/ { print $2, $NF }' | sort > "$work/$(basename "$elf").dynamic"
done
diff -u -- "$work/stock.so.dynamic" "$work/$library.dynamic"

{
    printf 'anland_commit=%s\nsource_sha256=%s\nstock_apk_sha256=%s\nstock_jni_sha256=%s\n' \
        "$commit" "$archive_sha" "$apk_sha" "$stock_sha"
    for patch_file in "${patches[@]}"; do
        patch_sha=$(sha256sum < "$patch_file")
        printf 'patch=%s\npatch_sha256=%s\n' "${patch_file##*/}" "${patch_sha%% *}"
    done
    printf 'ndk=%s\nandroid_api=30\nabi=arm64-v8a\n' "$ndk_version"
    "$cmake/bin/cmake" --version | sed -n '1p'
    printf 'ninja=%s\n' "$("$cmake/bin/ninja" --version)"
    printf 'load_segment_alignment=16384\nextract_native_libs=true\njni_methods=25\n'
    cat "$work/$library.dynamic"
} > "$result/source.txt"
(cd "$result" && sha256sum -- "$library" source.txt jni.tsv > SHA256SUMS)

mkdir -- "$output"
install -m 0644 "$result/$library" "$result/source.txt" "$result/jni.tsv" "$result/SHA256SUMS" "$output/"
printf 'Created %s/%s\n' "$output" "$library"
