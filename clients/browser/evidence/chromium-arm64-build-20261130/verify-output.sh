#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

if [[ $# -lt 2 || $# -gt 4 ]]; then
    printf 'Usage: %s BUILD_DIRECTORY BUILD_RUN_DIRECTORY [ARM64_DYNAMIC_LOADER [NEW_RUNTIME_TARBALL]]\n' "$0" >&2
    exit 2
fi

build=$(cd -- "$1" && pwd)
run=$(cd -- "$2" && pwd)
loader=${3:-}
runtime=
if [[ -n ${4:-} ]]; then
    runtime=$(realpath -m -- "$4")
fi

if [[ ! -s $run/finished || ! -f $run/exit || $(<"$run/exit") != 0 ]]; then
    printf 'The build wrapper has not recorded a successful exit.\n' >&2
    exit 1
fi
printf 'build_finished=%s\n' "$(<"$run/finished")"
cd -- "$build"

executables=(chrome chrome_sandbox chrome_crashpad_handler)
libraries=(libEGL.so libGLESv2.so libvk_swiftshader.so libvulkan.so.1)
resources=(chrome_100_percent.pak chrome_200_percent.pak icudtl.dat locales/en-US.pak
    resources.pak snapshot_blob.bin v8_context_snapshot.bin vk_swiftshader_icd.json)

for name in "${executables[@]}" "${libraries[@]}" "${resources[@]}"; do
    if [[ ! -s $name ]]; then
        printf 'Missing or empty Chromium output: %s\n' "$name" >&2
        exit 1
    fi
done

for name in "${executables[@]}" "${libraries[@]}"; do
    flags=$(readelf -hW -- "$name")
    if ! grep -Eq 'Class:[[:space:]]+ELF64$' <<<"$flags" ||
       ! grep -Eq 'Machine:[[:space:]]+AArch64$' <<<"$flags"; then
        printf 'Expected an AArch64 ELF64 artifact: %s\n' "$name" >&2
        exit 1
    fi
    printf '\n[%s NEEDED]\n' "$name"
    readelf -dW -- "$name" | awk '/\(NEEDED\)/ {print $NF}'
done

for name in "${executables[@]}"; do
    if ! readelf -lW -- "$name" | awk '
        /Requesting program interpreter: \/lib\/ld-linux-aarch64\.so\.1\]/ { found = 1 }
        END { exit !found }
    '; then
        printf 'Expected the Debian ARM64 interpreter in %s\n' "$name" >&2
        exit 1
    fi
done

if [[ -n $loader ]]; then
    for name in "${executables[@]}" "${libraries[@]}"; do
        printf '\n[%s loader resolution]\n' "$name"
        "$loader" --library-path "$build" --list "./$name"
    done
fi

printf '\n[SHA-256]\n'
sha256sum -- "${executables[@]}" "${libraries[@]}" "${resources[@]}"

if [[ -n $runtime ]]; then
    stage=$(mktemp -d)
    archive=
    trap 'rm -r -- "$stage"; if [[ -n $archive ]]; then rm -- "$archive"; fi' EXIT
    install -m 0755 -- "${executables[@]}" "$stage/"
    install -m 0644 -- "${libraries[@]}" "$stage/"
    for name in "${resources[@]}"; do
        install -D -m 0644 -- "$name" "$stage/$name"
    done
    mv -- "$stage/chrome_sandbox" "$stage/chrome-sandbox"
    (
        cd -- "$stage"
        sha256sum -- chrome chrome-sandbox chrome_crashpad_handler "${libraries[@]}" "${resources[@]}" >SHA256SUMS
    )
    chmod 0755 -- "$stage"
    archive=$(mktemp --tmpdir="$(dirname -- "$runtime")" .chromium-candidate.XXXXXXXX)
    tar --directory="$stage" --sort=name --owner=0 --group=0 --numeric-owner -czf "$archive" .
    ln -T -- "$archive" "$runtime"
    sha256sum -- "$runtime"
fi
