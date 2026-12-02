#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"

usage() {
    cat >&2 <<'USAGE'
usage: stage-runtime.sh DEST [--bridge PATH] [--shim PATH]
Stages the explicitly imported Debian arm64 VA bridge into an isolated prefix.
No system path is modified. DEST must not exist or must be empty.
USAGE
    exit 2
}

[[ $# -ge 1 ]] || usage
dest=$1; shift
bridge=/usr/lib/aarch64-linux-gnu/libgallium-27.0.0-devel.so
shim=/usr/lib/aarch64-linux-gnu/libtva_drm_shim_wayland.so
while [[ $# -gt 0 ]]; do
    case "$1" in
        --bridge) bridge=${2:?missing path}; shift 2 ;;
        --shim) shim=${2:?missing path}; shift 2 ;;
        *) usage ;;
    esac
done

export VAAPI_SOURCES_LOCK=$(vaapi_repo_root)/vaapi/sources.lock
want_bridge=$(lock_value debian_bridge_so_sha256)
want_shim=$(lock_value debian_shim_so_sha256)
want_bridge_id=$(lock_value debian_bridge_build_id)
want_shim_id=$(lock_value debian_shim_build_id)
want_soname=$(lock_value debian_bridge_soname)
want_init=$(lock_value debian_bridge_va_init)

for f in "$bridge" "$shim"; do
    [[ -f $f ]] || { printf 'missing input ELF: %s\n' "$f" >&2; exit 1; }
    file "$f" | grep -q 'ELF 64-bit LSB shared object, ARM aarch64' || {
        printf 'not an ARM64 ELF shared object: %s\n' "$f" >&2; exit 1;
    }
done
[[ $(sha256_file "$bridge") == "$want_bridge" ]] || { printf 'bridge SHA256 mismatch: %s\n' "$bridge" >&2; exit 1; }
[[ $(sha256_file "$shim") == "$want_shim" ]] || { printf 'shim SHA256 mismatch: %s\n' "$shim" >&2; exit 1; }
[[ $(build_id "$bridge") == "$want_bridge_id" ]] || { printf 'bridge Build ID mismatch\n' >&2; exit 1; }
[[ $(build_id "$shim") == "$want_shim_id" ]] || { printf 'shim Build ID mismatch\n' >&2; exit 1; }
readelf -d "$bridge" | grep "SONAME.*\[$want_soname\]" >/dev/null || { printf 'bridge SONAME mismatch\n' >&2; exit 1; }
nm -D --defined-only "$bridge" | grep -F "$want_init@@" >/dev/null || { printf 'bridge VA init symbol mismatch\n' >&2; exit 1; }

if [[ -e $dest ]] && [[ -n $(find "$dest" -mindepth 1 -maxdepth 1 -print -quit) ]]; then
    printf 'refusing non-empty staging directory: %s\n' "$dest" >&2
    exit 1
fi
mkdir -p "$dest/usr/lib/aarch64-linux-gnu/dri" "$dest/usr/share/doc/mmga-vaapi"
install -m 0644 "$bridge" "$dest/usr/lib/aarch64-linux-gnu/$want_soname"
install -m 0755 "$shim" "$dest/usr/lib/aarch64-linux-gnu/libtva_drm_shim_wayland.so"
ln -s "../$want_soname" "$dest/usr/lib/aarch64-linux-gnu/dri/termuxva_drv_video.so"
cat > "$dest/usr/share/doc/mmga-vaapi/runtime-manifest.txt" <<MANIFEST
stage_created_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)
source_bridge=$bridge
source_shim=$shim
bridge_sha256=$want_bridge
shim_sha256=$want_shim
bridge_build_id=$want_bridge_id
shim_build_id=$want_shim_id
bridge_soname=$want_soname
shim_soname=libtva_drm_shim_wayland.so
bridge_va_init=$want_init
provenance_boundary=imported Debian ARM64 ELF; no complete source-level rebuild proof
MANIFEST
printf 'staged VA bridge at %s\n' "$dest"
printf 'LIBVA_DRIVERS_PATH=%s/usr/lib/aarch64-linux-gnu/dri\n' "$dest"
printf 'LD_LIBRARY_PATH=%s/usr/lib/aarch64-linux-gnu%s\n' "$dest" '${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}'
