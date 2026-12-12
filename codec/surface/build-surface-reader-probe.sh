#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/scripts/ndk-avc.sh"
mapper_flags=()
gles_flags=()
gles_libs=()
output="$root/build/surface-reader-probe"
if [[ -n ${MMGA_MAPPER_HEADERS_DIR:-} ]]; then
    for header in android/hardware/graphics/mapper/IMapper.h cutils/native_handle.h; do
        if [[ ! -r $MMGA_MAPPER_HEADERS_DIR/$header ]]; then
            printf 'missing mapper header: %s\n' "$header" >&2
            exit 1
        fi
    done
    mapper_flags=(-DMMGA_MAPPER_METADATA -isystem "$MMGA_MAPPER_HEADERS_DIR")
    output="$root/build/surface-mapper-probe"
fi
if [[ ${MMGA_AHB_GLES:-0} == 1 ]]; then
    gles_flags=(-DMMGA_AHB_GLES)
    gles_libs=(-lEGL -lGLESv2)
    output="$root/build/surface-ahb-gles-probe"
    if [[ ${#mapper_flags[@]} != 0 ]]; then
        gles_flags+=(-DMMGA_AB24_HANDOFF)
        output="$root/build/surface-ab24-handoff-probe"
    fi
fi
compile=("$cc" --target=aarch64-linux-android35 --sysroot="$p/sysroot" \
  -resource-dir "$resource" -O2 -Wall -Wextra -Werror -std=c11 \
  "${mapper_flags[@]}" "${gles_flags[@]}" -I"$root/surface" -c)
"${compile[@]}" "$root/surface/surface_reader_probe.c" -o "$objects/reader.o"
link_objects=("$objects/reader.o")
if [[ ${#mapper_flags[@]} != 0 ]]; then
    "${compile[@]}" "$root/surface/mapper-metadata.c" -o "$objects/mapper.o"
    link_objects+=("$objects/mapper.o")
fi
if [[ ${#gles_flags[@]} != 0 ]]; then
    "${compile[@]}" "$root/surface/ahb_gles_probe.c" -o "$objects/gles.o"
    "${compile[@]}" "$root/surface/ab24-egl-fence.c" -o "$objects/ab24-egl-fence.o"
    link_objects+=("$objects/gles.o" "$objects/ab24-egl-fence.o")
    if [[ ${#mapper_flags[@]} != 0 ]]; then
        "${compile[@]}" "$root/surface/ab24-handoff.c" -o "$objects/ab24-handoff.o"
        link_objects+=("$objects/ab24-handoff.o")
    fi
fi
link_avc_probe 35 "$output" "${link_objects[@]}" "${gles_libs[@]}" \
    -lmediandk -landroid -lnativewindow -lsync
