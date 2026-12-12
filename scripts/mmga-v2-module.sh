#!/usr/bin/env bash
# Stage component files directly. Only the outer module needs an installer.
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
android=$repo/android

mmga_begin_module() {
    mkdir -p -- "$1"
    out=$(realpath -e -- "$1")
    work=$(mktemp -d -- "$out/.mmga.XXXXXXXX")
    trap 'rm -rf -- "$work"' EXIT
    umask 022
    module=$work/module
    install -d "$module"
    install -m 644 "$android/$2"/{customize.sh,skip_mount} "$module/"
}

mmga_finish_module() {
    local version name script
    version=$(sed -n 's/^version=//p' "$module/module.prop")
    name=$1-$version${2:-}.zip
    for script in "$module"/*.sh "$module"/components/*/*.sh; do
        if [[ -f $script ]]; then sh -n "$script"; fi
    done
    export TZ=UTC LC_ALL=C
    find "$module" -type f -exec touch -t 202612010000.00 {} +
    (cd "$module" && find . -type f -printf '%P\n' | sort | zip -q -X -9 "$work/$name" -@)
    unzip -tq "$work/$name" >&2
    (cd "$work" && sha256sum -- "$name" >"$name.sha256")
    mv -f -- "$work/$name" "$work/$name.sha256" "$out/"
    printf '%s\n' "$out/$name"
}

mmga_build_probe() {
    local cc=${MMGA_ANDROID_CC:-aarch64-linux-gnu-gcc}
    if ! command -v "$cc" >/dev/null; then
        printf 'Install the AArch64 GNU cross compiler or set MMGA_ANDROID_CC.\n' >&2
        return 1
    fi
    "$cc" -std=c11 -O2 -Wall -Wextra -Werror -static -s "$android/mmga-capabilities/kbase-query.c" -o "$1"
}

mmga_stage_capabilities() {
    local dest=$1 src=$android/mmga-capabilities
    install -d "$dest"
    install -m 644 "$src"/{classify.awk,module.prop,probe.sh,profiles.tsv,record.sh} "$dest/"
    install -m 755 "$src/boot-completed.sh" "$dest/"
    mmga_build_probe "$dest/kbase-query"
    if (( $# == 2 )); then
        bash "$repo/scripts/make-mmga-v2-driver-catalog.sh" "$2" >"$dest/drivers.tsv"
    else
        printf '%s\n' '# mmga-driver-catalog-v1' >"$dest/drivers.tsv"
    fi
}

mmga_stage_kbase() {
    local dest=$1 src=$android/mmga-kbase-opd2407
    [[ -f $2 ]] || { printf 'Expected a regular payload file: %s\n' "$2" >&2; return 1; }
    install -d "$dest/payload"
    install -m 644 -- "$2" "$dest/payload/mmga_mali_pidns.ko"
    printf '%s\n' '4cde3494f2d3cab75677ddcf396c1f1f0114f2891b99764940a887aa6b76ebca  mmga_mali_pidns.ko' \
        >"$dest/payload/SHA256SUMS"
    (cd "$dest/payload" && sha256sum --strict --check SHA256SUMS)
    awk -F '\t' '$1 == "opd2407-mt6897-r44-v1" && NF == 11 { print; count++ }
        END { exit (count != 1) }' "$android/mmga-capabilities/profiles.tsv" >"$dest/profile.tsv"
    install -m 644 "$src"/{adapter.sh,module.prop} "$dest/"
    install -m 755 "$src/service.sh" "$dest/"
}

mmga_stage_anland() {
    local dest=$1 src=$android/mmga-anland jni
    jni=$(realpath -e -- "$2")
    (
        cd -- "$jni" || exit 1
        sha256sum -c --strict SHA256SUMS
        printf '%s  libanland_consumer.so\n' 2e93c6ebbcf9d5990bbd2e453e60f3b267082288f5e4ab06eb70302d214f8901 | sha256sum -c --strict
        grep -qxF 'jni_methods=25' source.txt
        grep -qxF 'load_segment_alignment=16384' source.txt
    ) >&2
    install -d "$dest/payload"
    install -m 644 "$src/module.prop" "$android/opd2407-kernelsu/refresh-policy.sh" "$dest/"
    install -m 644 "$android/anland-overlay/identity.sh" "$dest/anland-identity.sh"
    install -m 644 "$android/anland-overlay/lifecycle.sh" "$dest/anland-lifecycle.sh"
    install -m 755 "$src/service.sh" "$dest/"
    install -m 644 "$jni"/{libanland_consumer.so,source.txt,jni.tsv,SHA256SUMS} "$dest/payload/"
}

mmga_stage_media() {
    local dest=$1 src=$android/mmga-media daemon_hash
    [[ -f $2 ]] || { printf 'Expected a regular payload file: %s\n' "$2" >&2; return 1; }
    install -d "$dest/payload"
    install -m 700 -- "$2" "$dest/payload/termux-va"
    daemon_hash=$(sha256sum <"$dest/payload/termux-va")
    daemon_hash=${daemon_hash%% *}
    case "$daemon_hash" in
        b025f2789ae4ed40a89947b4d2abf1cc7b8752037ca1791bf1eb772c63859e5c) ;;
        2597c87b955a7ca6b46c23423d6a2a275324246173d52693510f04d6e16b098d) touch "$dest/payload/hevc-p010" ;;
        *) printf 'Termux:VA payload does not match the qualified NV12 or HEVC P010 build. See android/mmga-media/README.md.\n' >&2
           return 1 ;;
    esac
    install -m 644 "$src/module.prop" "$dest/"
    install -m 644 "$android/media-bridge/lifecycle.sh" "$dest/media-lifecycle.sh"
    install -m 755 "$src/boot-completed.sh" "$dest/"
    printf '%s\n' "$3" >"$dest/container.name"
    chmod 0600 "$dest/container.name"
    printf '%s  termux-va\n' "$daemon_hash" >"$dest/payload/SHA256SUMS"
}
