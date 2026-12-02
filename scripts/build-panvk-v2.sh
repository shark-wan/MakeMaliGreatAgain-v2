#!/usr/bin/env bash
# Build the pinned Mesa 27 Kbase/Kraid candidate without replacing system Mesa.
set -euo pipefail

usage() {
    printf 'Usage: %s [--prepare-only] [--experimental-nc-import-fast-path] [--cross-file FILE --shader-tools DIRECTORY] [--native-file FILE] [--source MESA_CHECKOUT] NEW_OUTPUT_DIRECTORY\n' "${0##*/}"
}

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
mesa_url=https://github.com/lfdevs/mesa-for-android-container.git
mesa_commit=9bf1c21d848cc6995240682977302735878c900c
mesa_version=27.0.0-devel
runtime_prefix=/opt/mmga/mesa-27
libdir=lib/aarch64-linux-gnu
jobs=${JOBS:-6}
prepare_only=false
cross_build=false
nc_import_fast_path=false
source_checkout=
shader_tools=
machine_args=()

while (( $# )); do
    case $1 in
        --prepare-only) prepare_only=true ;;
        --experimental-nc-import-fast-path) nc_import_fast_path=true ;;
        --cross-file|--native-file|--source|--shader-tools)
            (( $# >= 2 )) || die "missing argument for $1"
            path=$(realpath -e -- "$2")
            if [[ $1 == --source ]]; then
                source_checkout=$path
            elif [[ $1 == --shader-tools ]]; then
                shader_tools=$path
            else
                machine_args+=("$1" "$path")
                if [[ $1 == --cross-file ]]; then cross_build=true; fi
            fi
            shift
            ;;
        -h|--help) usage; exit 0 ;;
        --) shift; break ;;
        -*) die "unknown argument: $1" ;;
        *) break ;;
    esac
    shift
done

if (( $# != 1 )); then usage >&2; exit 2; fi
[[ $jobs =~ ^[1-9][0-9]*$ ]] || die 'JOBS must be a positive number'
shader_programs=(mesa_clc vtn_bindgen2 panfrost_compile)
if [[ -n $shader_tools ]]; then
    for tool in "${shader_programs[@]}"; do
        [[ -x $shader_tools/$tool ]] || die "missing executable shader generator $shader_tools/$tool"
    done
    export PATH="$shader_tools:$PATH"
fi
if ! $prepare_only; then
    if ! $cross_build && [[ $(uname -m) != aarch64 ]]; then
        die 'provide an ARM64 Meson cross file when building on x86_64'
    fi
    if $cross_build && [[ -z $shader_tools ]]; then
        die 'cross builds require --shader-tools with the native generators from the pinned source'
    fi
    for tool in meson ninja readelf; do
        command -v "$tool" >/dev/null || die "install $tool"
    done
fi

out=$(realpath -m -- "$1")
mkdir -- "$out"
source_tree=$out/source
if [[ -z $source_checkout ]]; then
    git init --quiet "$source_tree"
    GIT_TERMINAL_PROMPT=0 git -C "$source_tree" fetch --depth=1 --no-tags "$mesa_url" "$mesa_commit"
    git -C "$source_tree" checkout --quiet --detach "$mesa_commit"
else
    git -C "$source_checkout" cat-file -e "$mesa_commit^{commit}" ||
        die "the supplied checkout lacks $mesa_commit"
    git init --quiet "$source_tree"
    git -C "$source_tree" fetch --quiet --depth=1 --no-tags "$source_checkout" "$mesa_commit"
    git -C "$source_tree" checkout --quiet --detach "$mesa_commit"
fi
[[ $(<"$source_tree/VERSION") == "$mesa_version" ]] || die 'unexpected Mesa version'

patches=(
    0002-release-kbase-sync-file-waiters.patch
    0003-split-kbase-cqs-waits.patch
    0005-allow-wayland-kopper-without-a-drm-node.patch
    0006-allow-c11-kbase-wait-label.patch
)
if $nc_import_fast_path; then
    patches+=(0007-experimental-skip-unused-kbase-import-lock.patch)
fi
for patch_name in "${patches[@]}"; do
    git -C "$source_tree" apply "$project/patches/panvk/$patch_name"
done
git -C "$source_tree" diff --check

mesa_args=(
    --prefix="$runtime_prefix" --libdir="$libdir" --buildtype=release
    -Dplatforms=x11,wayland -Dvulkan-drivers=panfrost -Dpanfrost-kmds=kbase
    -Dpanfrost-rust=true -Dgallium-drivers=zink -Dopengl=true -Degl=enabled
    -Dgles1=disabled -Dgles2=enabled -Dglx=dri -Dglvnd=enabled -Dgbm=enabled
    -Dlibunwind=disabled -Dvideo-codecs= -Dgallium-va=disabled
)
if [[ -n $shader_tools ]]; then
    mesa_args+=(-Dllvm=disabled -Dmesa-clc=system -Dprecomp-compiler=system)
else
    mesa_args+=(-Dllvm=enabled)
fi
{
    printf 'mesa_url=%s\nmesa_commit=%s\nmesa_version=%s\n' "$mesa_url" "$mesa_commit" "$mesa_version"
    if $nc_import_fast_path; then printf 'mesa_variant=nc-import-fast-path\n'; fi
    printf 'mesa_arguments='
    printf '%q ' "${mesa_args[@]}"
    printf '\n'
    (
        cd "$project/patches/panvk"
        sha256sum -- "${patches[@]}"
    )
} >"$out/BUILD-INPUTS.txt"

if $prepare_only; then
    printf 'Source tree: %s\n' "$source_tree"
    exit 0
fi

export MESA_GIT_SHA1_OVERRIDE=$mesa_commit
meson setup "$out/mesa-build" "$source_tree" "${machine_args[@]}" "${mesa_args[@]}"
meson compile -C "$out/mesa-build" -j "$jobs"
meson install -C "$out/mesa-build" --destdir "$out/stage" --no-rebuild

icd=$out/stage$runtime_prefix/$libdir/libvulkan_panfrost.so
LC_ALL=C readelf -h "$icd" |
    awk -F: '$1 ~ /Machine$/ && $2 ~ /AArch64/ { found=1 } END { exit !found }' ||
    die 'the staged PanVK ICD is not an ARM64 ELF'
LC_ALL=C readelf -Ws "$icd" |
    awk '$NF == "kraid_compile_nir" && $7 != "UND" { found=1 } END { exit !found }' ||
    die 'the staged PanVK ICD is missing the linked Kraid compiler'

{
    meson --version
    ninja --version
    for (( index=1; index<${#machine_args[@]}; index+=2 )); do
        sha256sum -- "${machine_args[index]}"
    done
    if [[ -n $shader_tools ]]; then
        for tool in "${shader_programs[@]}"; do
            sha256sum -- "$shader_tools/$tool"
        done
    fi
} >"$out/BUILD-TOOLS.txt"
(
    cd "$out/stage"
    find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum --
) >"$out/STAGE-SHA256SUMS"
printf 'Mesa staging root: %s\n' "$out/stage"
