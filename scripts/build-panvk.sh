#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
ref="$project/CanKaoProjects/zenithblue-oss/panvk-kbase-android"
ref_commit=cf70e02b918e1864cbcd746a7fefa57b96c673ce
mesa_commit=5a07217f034b3e50d8c7c7794f97a2df1742613b
wayland_commit=87cc8a8728a923fc57938faa81ba0e74f34ecdc7
profile=g615-v11-csf
patch_digest=sha256:9feec2a2a9f35bc0b92b8546efc0d25b71ce9388d531890e3614eea8928f6885
jobs=${JOBS:-4}
trace_bo=${MMGA_BUILD_PANVK_BO_TRACE:-0}

if (( $# > 1 )) || [[ $(uname -m) != aarch64 || ! $jobs =~ ^[1-9][0-9]*$ || ! $trace_bo =~ ^[01]$ ]]; then
    printf 'Usage on ARM64: JOBS=4 MMGA_BUILD_PANVK_BO_TRACE=0 %s [build-parent-directory]\n' "$0" >&2
    exit 2
fi
if [[ ! -d $ref/.git ]] || ! git -C "$ref" cat-file -e "$ref_commit^{commit}" 2>/dev/null; then
    printf 'Missing reference commit %s in %s\n' "$ref_commit" "$ref" >&2
    exit 1
fi

parent=${1:-$project/build/panvk}
mkdir -p -- "$parent"
work=$(mktemp -d -- "$(realpath -e -- "$parent")/source.XXXXXXXX")
printf 'Build directory: %s\n' "$work"
mkdir "$work/panvk-reference"
git -C "$ref" archive "$ref_commit" -- sources.lock profiles patches meson \
    scripts/apply-patches.sh scripts/compute-patch-series-id.py |
    tar -xf - -C "$work/panvk-reference"
inputs=$work/panvk-reference
actual_digest=$(python3 "$inputs/scripts/compute-patch-series-id.py" --profile "$profile")
if [[ $actual_digest != "$patch_digest" ]]; then
    printf 'Unexpected %s patch input digest: %s\n' "$profile" "$actual_digest" >&2
    exit 1
fi

fetch_commit() {
    local tree=$1 url=$2 commit=$3 cache
    for cache in "$project"/build/panvk/source.*/"$(basename "$tree")"; do
        [[ -d "$cache/.git" ]] || continue
        if git -C "$cache" cat-file -e "$commit^{commit}" 2>/dev/null; then
            printf 'Using cached source commit %s from %s\n' "$commit" "$cache"
            git -C "$cache" worktree add --quiet --detach "$tree" "$commit"
            return
        fi
    done

    git init -q "$tree"
    GIT_TERMINAL_PROMPT=0 git -C "$tree" fetch --depth=1 --no-tags "$url" "$commit"
    git -C "$tree" checkout --quiet --detach "$commit"
}

fetch_commit "$work/mesa" https://gitlab.freedesktop.org/mesa/mesa.git "$mesa_commit"
sh "$inputs/scripts/apply-patches.sh" --profile "$profile" --mesa "$work/mesa"
local_patches=(
    0001-fix-command-pool-autotrim-build.patch
    0002-release-kbase-sync-file-waiters.patch
    0003-split-kbase-cqs-waits.patch
    0004-keep-csf-helper-address-64-bit.patch
    0005-allow-wayland-kopper-without-a-drm-node.patch
)
if [[ $trace_bo == 1 ]]; then
    local_patches+=(0006-trace-kbase-bo-lifetime.patch)
fi
for local_patch in "${local_patches[@]}"; do
    git -C "$work/mesa" apply "$project/patches/panvk/$local_patch"
done
# Draws using a logic op read the destination and must refresh the CSF draw flags.
git -C "$work/mesa" apply \
    "$inputs/patches/jm-v7-wip/0138-panvk-a-logic-op-reads-the-destination-no-forward-pi.patch" \
    "$inputs/patches/jm-v7-wip/0144-panvk-csf-re-emit-the-DCD-flags-when-the-logic-op-ch.patch"
fetch_commit "$work/wayland" https://gitlab.freedesktop.org/wayland/wayland.git "$wayland_commit"

meson setup "$work/wayland-build" "$work/wayland" --wrap-mode=nofallback \
    --prefix="$work/wayland-prefix" --libdir=lib --buildtype=release \
    -Ddocumentation=false -Dtests=false -Ddtd_validation=false
ninja -j "$jobs" -C "$work/wayland-build"
meson install -C "$work/wayland-build" --no-rebuild

export PKG_CONFIG_PATH="$work/wayland-prefix/lib/pkgconfig"
export PATH="$work/wayland-prefix/bin:$PATH"
meson setup "$work/mesa-build" "$work/mesa" \
    --native-file "$inputs/meson/linux-aarch64-native.ini" --wrap-mode=nofallback \
    --prefix=/usr --libdir=lib/aarch64-linux-gnu --buildtype=release \
    -Dplatforms=x11,wayland -Dvulkan-drivers=panfrost -Dpanfrost-kmds=kbase \
    -Dgallium-drivers=zink -Dopengl=true -Degl=enabled -Dgles1=disabled \
    -Dgles2=enabled -Dglx=dri -Dglvnd=enabled -Dgbm=enabled -Dllvm=enabled \
    -Dlibunwind=disabled -Dvideo-codecs= -Dgallium-va=disabled
ninja -j "$jobs" -C "$work/mesa-build"
meson install -C "$work/mesa-build" --destdir "$work/stage" --no-rebuild
{
    printf 'reference_commit=%s\nmesa_commit=%s\nwayland_commit=%s\n' \
        "$ref_commit" "$mesa_commit" "$wayland_commit"
    printf 'profile=%s\nprofile_patch_digest=%s\n' "$profile" "$patch_digest"
    (
        cd "$project/patches/panvk"
        sha256sum "${local_patches[@]}"
    )
    (
        cd "$work/stage"
        sha256sum usr/lib/aarch64-linux-gnu/libvulkan_panfrost.so
    )
} > "$work/BUILD-PROVENANCE.txt"
printf 'Mesa staging root: %s\nWayland prefix: %s\n' "$work/stage" "$work/wayland-prefix"
