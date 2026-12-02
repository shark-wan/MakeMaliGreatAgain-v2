#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
reference=${MMGA_ANLAND_REFERENCE:-$project/CanKaoProjects/SuperTurtleDev/anland}
cache=${MMGA_ANLAND_CACHE:-/root/MakeMaliGreatAgain/build/anland}
anland_commit=715e8e08c246d0f1808a39c3d2d27e53d9ea8a30
kwin_src_version='4:6.3.6-1+deb13u1'
xwayland_src_version='2:24.1.6-1'
kwin_version='6.3.6-1+deb13u1'
xwayland_version='24.1.6-1'
jobs=${JOBS:-3}

usage() {
    printf 'Usage on aarch64 Debian 13 as root:\n' >&2
    printf '  JOBS=3 %s [--verify-cache|--verify-source|--build] [OUTPUT_PARENT]\n' "$0" >&2
    printf 'JOBS must be 1..3; cache default: %s\n' "$cache" >&2
    exit 2
}

mode=verify-cache
case ${1:-} in
    --verify-cache|--verify-source|--build) mode=${1#--}; shift ;;
esac
(( $# <= 1 )) || usage
[[ $EUID -eq 0 && $(uname -m) == aarch64 && $jobs =~ ^[1-3]$ ]] || usage
if ! git -C "$reference" cat-file -e "$anland_commit^{commit}" 2>/dev/null; then
    printf 'Missing Anland 5.24 commit %s in %s\n' "$anland_commit" "$reference" >&2
    exit 1
fi

parent=${1:-$project/build/anland}
mkdir -p -- "$parent"
parent=$(realpath -e -- "$parent")
out=$(mktemp -d -- "$parent/debs.XXXXXXXX")
printf 'Output directory: %s\n' "$out"

log_step() {
    local name=$1
    shift
    if ! "$@" >"$out/$name.log" 2>&1; then
        tail -40 "$out/$name.log" >&2
        printf 'See %s/%s.log\n' "$out" "$name" >&2
        return 1
    fi
}

cached_deb() {
    find "$cache/build.yNIRs3vh/rootfs/build" -maxdepth 1 -type f -name "$1" -print -quit
}

cache_source_check() {
    local actual
    actual=$(sha256sum "$cache/debian/sources/$2" | cut -d' ' -f1)
    if [[ $actual != "$1" ]]; then
        printf 'Cached source checksum mismatch: %s\n' "$cache/debian/sources/$2" >&2
        return 1
    fi
}

verify_debs() {
    local dir=$1
    local kwin_wayland libkwin6 kwin_common kwin_data xwayland
    kwin_wayland="$dir/kwin-wayland_${kwin_version}_arm64.deb"
    libkwin6="$dir/libkwin6_${kwin_version}_arm64.deb"
    kwin_common="$dir/kwin-common_${kwin_version}_arm64.deb"
    kwin_data="$dir/kwin-data_${kwin_version}_all.deb"
    xwayland="$dir/xwayland_${xwayland_version}_arm64.deb"
    for deb in "$kwin_wayland" "$libkwin6" "$kwin_common" "$kwin_data" "$xwayland"; do
        [[ -r $deb ]] || { printf 'Missing built deb: %s\n' "$deb" >&2; return 1; }
        dpkg-deb --info "$deb" >/dev/null
    done
    [[ $(dpkg-deb -f "$kwin_wayland" Package) == kwin-wayland ]] || {
        printf 'Unexpected kwin-wayland package name\n' >&2; return 1;
    }
    [[ $(dpkg-deb -f "$kwin_wayland" Version) == "$kwin_src_version" ]] || {
        printf 'Unexpected kwin-wayland version\n' >&2; return 1;
    }
    [[ $(dpkg-deb -f "$kwin_wayland" Architecture) == arm64 ]] || {
        printf 'Unexpected kwin-wayland architecture\n' >&2; return 1;
    }
    [[ $(dpkg-deb -f "$libkwin6" Package) == libkwin6 ]] || {
        printf 'Unexpected libkwin6 package name\n' >&2; return 1;
    }
    [[ $(dpkg-deb -f "$libkwin6" Version) == "$kwin_src_version" ]] || {
        printf 'Unexpected libkwin6 version\n' >&2; return 1;
    }
    [[ $(dpkg-deb -f "$libkwin6" Architecture) == arm64 ]] || {
        printf 'Unexpected libkwin6 architecture\n' >&2; return 1;
    }
    [[ $(dpkg-deb -f "$xwayland" Package) == xwayland ]] || {
        printf 'Unexpected xwayland package name\n' >&2; return 1;
    }
    [[ $(dpkg-deb -f "$xwayland" Version) == "$xwayland_src_version" ]] || {
        printf 'Unexpected xwayland version\n' >&2; return 1;
    }
    [[ $(dpkg-deb -f "$xwayland" Architecture) == arm64 ]] || {
        printf 'Unexpected xwayland architecture\n' >&2; return 1;
    }
    local check
    check=$(mktemp -d -- "$out/mmga-deb-check.XXXXXXXX")
    dpkg-deb -x "$kwin_wayland" "$check/kwin-wayland"
    dpkg-deb -x "$libkwin6" "$check/libkwin6"
    dpkg-deb -x "$xwayland" "$check/xwayland"
    strings "$check/kwin-wayland/usr/bin/kwin_wayland" | grep -Fx 'ANLAND_SOCKET' >/dev/null
    strings "$check/libkwin6/usr/lib/aarch64-linux-gnu/libkwin.so.6.3.6" |
        grep -F 'AnlandBackend' >/dev/null
    strings "$check/xwayland/usr/bin/Xwayland" | grep -Fx 'XWAYLAND_GBM_DEVICE' >/dev/null
    printf 'KWin/Xwayland Anland and GBM patch markers verified\n'
    sha256sum "$kwin_wayland" "$libkwin6" "$kwin_common" "$kwin_data" "$xwayland" |
        tee "$out/debs.sha256"
}

verify_cache() {
    cache_source_check 27f2205f06d58f1d1f480d2a94ae24022c2f95b9c1fdc5a549f8e143713fce12 kwin_6.3.6.orig.tar.xz
    cache_source_check 90e678b292f0017a47362cb4876c99516d5e18148bcda728d68f773bfcac8e84 kwin_6.3.6-1+deb13u1.debian.tar.xz
    cache_source_check 737e612ca36bbdf415a911644eb7592cf9389846847b47fa46dc705bd754d2d7 xwayland_24.1.6.orig.tar.xz
    cache_source_check fcfc0c634b7aaaa059c2e9337da2330c6b5c20b084009494d144c34bac9715ef xwayland_24.1.6-1.debian.tar.xz
    local dir="$cache/build.yNIRs3vh/rootfs/build"
    local kwin libkwin common data xwayland
    kwin=$(cached_deb "kwin-wayland_${kwin_version}_arm64.deb")
    libkwin=$(cached_deb "libkwin6_${kwin_version}_arm64.deb")
    common=$(cached_deb "kwin-common_${kwin_version}_arm64.deb")
    data=$(cached_deb "kwin-data_${kwin_version}_all.deb")
    xwayland=$(cached_deb "xwayland_${xwayland_version}_arm64.deb")
    for deb in "$kwin" "$libkwin" "$common" "$data" "$xwayland"; do
        [[ -n $deb ]] || { printf 'Cached debs are incomplete in %s\n' "$dir" >&2; return 1; }
    done
    verify_debs "$dir"
}

source_hashes() {
    local src="$cache/debian/sources"
    (
        cd "$src"
        sha256sum -c <<'LIST'
27f2205f06d58f1d1f480d2a94ae24022c2f95b9c1fdc5a549f8e143713fce12  kwin_6.3.6.orig.tar.xz
90e678b292f0017a47362cb4876c99516d5e18148bcda728d68f773bfcac8e84  kwin_6.3.6-1+deb13u1.debian.tar.xz
737e612ca36bbdf415a911644eb7592cf9389846847b47fa46dc705bd754d2d7  xwayland_24.1.6.orig.tar.xz
fcfc0c634b7aaaa059c2e9337da2330c6b5c20b084009494d144c34bac9715ef  xwayland_24.1.6-1.debian.tar.xz
LIST
    )
}

prepare_anland_overlay() {
    local work=$1
    rm -rf "$work/anland"
    mkdir -p "$work/anland"
    git -C "$reference" archive "$anland_commit" -- consumers producers/kde libdisplay_producer common |
        tar -xf - -C "$work/anland"
    overlay="$work/anland/producers/kde/Debian13_v5"
}

prepare_source_tree() {
    local rootfs=$1 work=$2
    mkdir -p "$rootfs/build"
    cp -a -- "$cache"/debian/sources/. "$rootfs/build/"
    rm -rf "$rootfs/build/kwin-6.3.6" "$rootfs/build/xwayland-24.1.6"
    prepare_anland_overlay "$work"
    chroot "$rootfs" /bin/bash -c \
        'cd /build && dpkg-source -x kwin_6.3.6-1+deb13u1.dsc && dpkg-source -x xwayland_24.1.6-1.dsc'
}

prepare_offline_source_tree() {
    local source_root=$1 work=$2
    mkdir -p "$source_root"
    cp -- \
        "$cache/debian/sources/kwin_6.3.6-1+deb13u1.dsc" \
        "$cache/debian/sources/kwin_6.3.6.orig.tar.xz" \
        "$cache/debian/sources/kwin_6.3.6.orig.tar.xz.asc" \
        "$cache/debian/sources/kwin_6.3.6-1+deb13u1.debian.tar.xz" \
        "$cache/debian/sources/xwayland_24.1.6-1.dsc" \
        "$cache/debian/sources/xwayland_24.1.6.orig.tar.xz" \
        "$cache/debian/sources/xwayland_24.1.6-1.debian.tar.xz" \
        "$source_root/"
    (
        cd "$source_root"
        dpkg-source -x kwin_6.3.6-1+deb13u1.dsc
        dpkg-source -x xwayland_24.1.6-1.dsc
    )
    prepare_anland_overlay "$work"
}

verify_patched_sources() {
    local source_root=$1
    local diagnostics_patch="$project/patches/anland/0002-kwin-transition-diagnostics.patch"
    patch --batch --forward --dry-run -p1 -d "$source_root/kwin-6.3.6" -i "$overlay/kwin.patch"
    patch --batch --forward --dry-run -p1 -d "$source_root/xwayland-24.1.6" -i "$overlay/xwayland.patch"
    cp -aL "$overlay/kwin/." "$source_root/kwin-6.3.6/"
    patch --batch --forward -p1 -d "$source_root/kwin-6.3.6" -i "$overlay/kwin.patch"
    patch --batch --forward -p1 -d "$source_root/xwayland-24.1.6" -i "$overlay/xwayland.patch"
    patch --batch --forward --dry-run -p1 -d "$source_root/kwin-6.3.6" -i "$diagnostics_patch"
    patch --batch --forward -p1 -d "$source_root/kwin-6.3.6" -i "$diagnostics_patch"
    test -f "$source_root/kwin-6.3.6/src/backends/anland/anland_backend.cpp"
    test -f "$source_root/kwin-6.3.6/src/backends/anland/libdisplay_producer/display_producer.c"
    grep -F 'Anland session invalidated; source' \
        "$source_root/kwin-6.3.6/src/backends/anland/anland_backend.cpp"
    grep -F 'ANLAND_SCENE_DROP_INVALIDATED' \
        "$source_root/kwin-6.3.6/src/backends/anland/anland_backend.cpp"
    grep -F XWAYLAND_GBM_DEVICE "$source_root/xwayland-24.1.6/hw/xwayland/xwayland-glamor-gbm.c"
    grep -F xwl_present_wait_acquire_fence_avail \
        "$source_root/xwayland-24.1.6/hw/xwayland/xwayland-present.c"
    printf 'KWin/Xwayland source overlay and patch checks passed\n'
}

if [[ $mode == verify-cache ]]; then
    verify_cache
    printf 'Cached packages verified: %s\n' "$out"
    exit 0
fi

log_step source-hashes source_hashes

if [[ $mode == verify-source ]]; then
    work=$(mktemp -d -- "$out/source.XXXXXXXX")
    source_root="$work/build"
    prepare_offline_source_tree "$source_root" "$work"
    verify_patched_sources "$source_root"
    printf 'Source apply check passed: %s\n' "$out"
    exit 0
fi

work=$(mktemp -d -- "$out/source.XXXXXXXX")
rootfs="$work/rootfs"
[[ $mode == build ]] || usage
log_step bootstrap mmdebstrap --mode=root --variant=buildd --include=ca-certificates \
    trixie "$rootfs" 'deb http://deb.debian.org/debian trixie main'
cat >"$rootfs/etc/apt/sources.list" <<'SOURCES'
deb https://deb.debian.org/debian trixie main
deb-src https://deb.debian.org/debian trixie main
deb https://deb.debian.org/debian trixie-updates main
deb-src https://deb.debian.org/debian trixie-updates main
deb https://deb.debian.org/debian-security trixie-security main
deb-src https://deb.debian.org/debian-security trixie-security main
SOURCES
prepare_source_tree "$rootfs" "$work"
verify_patched_sources "$rootfs/build"
in_build_root=(chroot "$rootfs" /usr/bin/env DEBIAN_FRONTEND=noninteractive)
log_step apt-update "${in_build_root[@]}" apt-get update
log_step build-deps "${in_build_root[@]}" apt-get -y --no-install-recommends build-dep \
    "kwin=$kwin_src_version" "xwayland=$xwayland_src_version"
for source in xwayland-24.1.6 kwin-6.3.6; do
    printf 'Building %s with JOBS=%s\n' "$source" "$jobs"
    log_step "$source" "${in_build_root[@]}" DEB_BUILD_OPTIONS="nocheck parallel=$jobs" \
        /bin/bash -c 'cd "/build/$1" && dpkg-buildpackage -b -uc -us -j"$2"' bash "$source" "$jobs"
done
verify_debs "$rootfs/build"
printf 'Build completed: %s\n' "$out"
