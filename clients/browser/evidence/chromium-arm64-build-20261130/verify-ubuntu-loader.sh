#!/usr/bin/env bash
set -euo pipefail

if (( $# < 3 )); then
    printf 'Usage: %s UBUNTU_ROOTFS BUILD_DIRECTORY [--library-directory DIRECTORY] ELF [ELF...]\n' "$0" >&2
    exit 2
fi

root=$(realpath -e -- "$1")
build=$(realpath -e -- "$2")
shift 2
if [[ ! -e $root/usr/lib/ld-linux-aarch64.so.1 || ! -f $root/etc/ld.so.cache ||
      $(readlink -- "$root/lib") != usr/lib ]]; then
    printf 'Expected the Ubuntu ARM64 loader, ld.so cache and merged /usr.\n' >&2
    exit 2
fi

qemu=$(command -v qemu-aarch64)
namespace=(bwrap --unshare-all --die-with-parent --clearenv --setenv LC_ALL C --tmpfs /
    --ro-bind "$root/usr" /usr --symlink usr/lib /lib
    --ro-bind "$root/etc/ld.so.cache" /etc/ld.so.cache
    --ro-bind "$qemu" /mmga-abi/qemu-aarch64
    --ro-bind "$build" /mmga-abi/chromium)
libraries=/mmga-abi/chromium
if [[ $1 == --library-directory ]]; then
    if (( $# < 3 )); then
        printf 'Expected a library directory and at least one ELF name.\n' >&2
        exit 2
    fi
    namespace+=(--ro-bind "$(realpath -e -- "$2")" /mmga-abi/extra-libs)
    libraries+=:/mmga-abi/extra-libs
    shift 2
fi

loader=("${namespace[@]}" -- /mmga-abi/qemu-aarch64 -L / /lib/ld-linux-aarch64.so.1)
printf '[Ubuntu ARM64 loader control]\n'
"${loader[@]}" --list /usr/lib/aarch64-linux-gnu/libc.so.6

failed=0
for name; do
    if [[ $name == */* || ! -s $build/$name ]]; then
        printf 'Expected an ELF file in the build directory: %s\n' "$name" >&2
        exit 2
    fi
    printf '\n[%s]\n' "$name"
    status=0
    "${loader[@]}" --library-path "$libraries" --list "/mmga-abi/chromium/$name" || status=$?
    printf 'exit=%s\n' "$status"
    if (( status != 0 )); then
        failed=1
    fi
done
exit "$failed"
