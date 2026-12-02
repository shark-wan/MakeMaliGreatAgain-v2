#!/usr/bin/env bash
# Read the two LK partitions over USB ADB and compare them with the .700 OTA.
set -euo pipefail
umask 077

fail() { printf 'capture-opd2407-lk: %s\n' "$*" >&2; exit 1; }
[[ $# == 2 ]] || fail 'usage: capture-opd2407-lk.sh EXPECTED_ANDROID_BOOT_ID OUTPUT_DIR'
expected_boot=$1
output=$2
[[ $expected_boot =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] || fail 'invalid expected boot ID'
ota_size=7946240
ota_sha=b1959f7279220a1283df93fdac0c2680f2edd4583f284fb8087cff227af0a403
adb_device=(adb -s "${ANDROID_SERIAL:?Set ANDROID_SERIAL to the OPD2407 USB ADB serial}")

device() { timeout -k 2s 10s "${adb_device[@]}" shell -T "$@"; }
check_boot() {
    local boot
    boot=$(device cat /proc/sys/kernel/random/boot_id) || fail 'cannot read Android boot ID'
    [[ $boot == "$expected_boot" ]] || fail 'Android boot ID differs from expected'
}

check_boot
[[ $(device getprop ro.product.model) == OPD2407 ]] || fail 'expected OPD2407'
[[ $(device id -u) == 0 ]] || fail 'ADB shell must be root'
suffix=$(device getprop ro.boot.slot_suffix)
[[ $suffix == _a || $suffix == _b ]] || fail 'unexpected running slot suffix'
incremental=$(device getprop ro.build.version.incremental)
mkdir -- "$output"

for slot in a b; do
    check_boot
    name=lk_$slot
    node=/dev/block/by-name/$name
    size=$(device "test -b '$node' && blockdev --getsize64 '$node'") || fail "cannot read $name size"
    [[ $size =~ ^[1-9][0-9]{0,8}$ ]] && ((size <= 134217728)) || fail "invalid $name size: $size"
    image=$output/$name.img
    timeout -k 2s 30s "${adb_device[@]}" exec-out "dd if='$node' bs=1M status=none" >"$image.part"
    [[ $(stat -c '%s' -- "$image.part") == "$size" ]] || fail "$name read was incomplete"
    mv -- "$image.part" "$image"
    digest=$(sha256sum <"$image")
    prefix_digest=unavailable
    ota_match=shorter_than_ota
    if ((size >= ota_size)); then
        prefix_digest=$(head -c "$ota_size" -- "$image" | sha256sum)
        ota_match=0
        [[ ${prefix_digest%% *} != "$ota_sha" ]] || ota_match=1
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$size" "${digest%% *}" \
        "${prefix_digest%% *}" "$ota_match" >>"$output/partitions.tsv.part"
done

check_boot
[[ $(device getprop ro.boot.slot_suffix) == "$suffix" ]] || fail 'running slot suffix changed during capture'
mv -- "$output/partitions.tsv.part" "$output/partitions.tsv"
printf 'android_boot_id=%s\ncurrent_slot_suffix=%s\nandroid_incremental=%s\n' \
    "$expected_boot" "$suffix" "$incremental" >"$output/device.txt"
printf 'ota_size=%s\nota_sha256=%s\n' "$ota_size" "$ota_sha" >>"$output/device.txt"
cat -- "$output/device.txt"
printf 'partition\tsize\tsha256\tota_prefix_sha256\tota_prefix_matches\n'
cat -- "$output/partitions.tsv"
