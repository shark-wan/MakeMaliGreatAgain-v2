#!/usr/bin/env bash
set -euo pipefail

fail() { printf 'vendor_dlkm: %s\n' "$*" >&2; exit 1; }

if [[ $# != 2 ]]; then
    printf 'Usage: %s CAPTURED_VBMETA_IMG STOCK_VENDOR_DLKM_IMG\n' "$0" >&2
    exit 2
fi
vbmeta=$1
image=$2
[[ -f $vbmeta && -f $image ]] || fail 'both inputs must be regular image files'
for tool in sha256sum veritysetup dump.erofs; do
    command -v "$tool" >/dev/null || fail "missing tool: $tool"
done

# The 2026-11-29 captures of vbmeta_a and vbmeta_b are byte-identical.
read -r vbmeta_hash _ < <(sha256sum < "$vbmeta")
[[ $vbmeta_hash == 1c81207f888cc52f12f4e5c558772a236b32cdb4e946afaa5b0860347f63a9fd ]] ||
    fail 'vbmeta differs from the captured OPD2407 .700 slots'
printf 'vbmeta_sha256=%s\n' "$vbmeta_hash"

# Hashtree parameters from the vendor_dlkm descriptor in that vbmeta.
root_digest=795adfe4710c379d085bdd980dcdcc745428f0c5bec6ce67b1be363613e7c5ef
salt=6c24e86c0546f0866670a026f8969d5e8d58c93adf6bf730638574ba407abbc0
veritysetup --format=1 --no-superblock --hash=sha256 --salt="$salt" \
    --data-blocks=5189 --data-block-size=4096 --hash-block-size=4096 \
    --hash-offset=21254144 verify "$image" "$image" "$root_digest" ||
    fail 'data or hash tree does not match the captured vbmeta descriptor'
printf 'vendor_dlkm_verity_root=%s\n' "$root_digest"

# The full OTA digest also covers bytes outside the verity test, including FEC and the footer.
read -r image_hash _ < <(sha256sum < "$image")
[[ $image_hash == 416e121cdd48069a5ef6218cc2b4daa01fa0153fb820584374af80c2d66e28d6 ]] ||
    fail 'vendor_dlkm differs from the complete OPD2407 .700 OTA image'
printf 'vendor_dlkm_sha256=%s\n' "$image_hash"

module=/lib/modules/mali_kbase_mt6897_r44.ko
module_hash=$(dump.erofs --cat --path="$module" "$image" | sha256sum)
module_hash=${module_hash%% *}
[[ $module_hash == de21419f26644dd96a182881d4c1bcc1a98cc568b19c654526deea6a35fa347f ]] ||
    fail 'Mali module differs from the captured stock module'
printf 'mali_kbase_sha256=%s\n' "$module_hash"
printf 'RESULT=PASS\n'
