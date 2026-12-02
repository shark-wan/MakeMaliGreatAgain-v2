#!/system/bin/sh
# Read A/B state through the frozen Android BootControl AIDL V1 service.
set -efu

fail() { printf 'read-opd2407-boot-slots: %s\n' "$*" >&2; exit 1; }
[[ $# == 1 ]] || fail 'usage: read-opd2407-boot-slots.sh EXPECTED_ANDROID_BOOT_ID'
expected_boot=$1
boot=$(cat /proc/sys/kernel/random/boot_id)
[[ -n $boot && $boot == "$expected_boot" ]] || fail 'Android boot ID differs from expected'
[[ $(getprop ro.product.model) == OPD2407 ]] || fail 'expected OPD2407'
suffix=$(getprop ro.boot.slot_suffix)
instance=android.hardware.boot.IBootControl/default

service_call() {
    timeout -k 1s 5s /system/bin/service "$@"
}

scalar() {
    local method=$1 reply
    shift
    reply=$(service_call call "$instance" "$@") || fail "$method Binder call failed"
    # AIDL writes the status word before the value. Android service prints
    # both as eight-digit words followed by eight ASCII dots for values 0..4.
    set -- $reply
    [[ $# == 5 && $1 == Result: && $2 == 'Parcel(' && $3 == 00000000 &&
       $5 == "'........')" ]] || fail "$method unexpected Binder reply: $reply"
    case $4 in
        0000000[0-4]) printf '%s\n' "${4#0000000}" ;;
        *) fail "$method unexpected AIDL value: $reply" ;;
    esac
}

[[ $(service_call check "$instance") == "Service $instance: found" ]] ||
    fail 'BootControl AIDL instance unavailable on framework servicemanager'
version=$(scalar getInterfaceVersion 16777215)
[[ $version == 1 ]] || fail "unsupported BootControl AIDL version $version"
slots=$(scalar getNumberSlots 3)
[[ $slots == 2 ]] || fail "expected two A/B slots, HAL reported $slots"
current=$(scalar getCurrentSlot 2)
case "$current:$suffix" in
    0:_a|1:_b) ;;
    *) fail "current slot $current disagrees with bootloader suffix $suffix" ;;
esac
active=$(scalar getActiveBootSlot 1)
[[ $active == 0 || $active == 1 ]] || fail "invalid active slot $active"
merge=$(scalar getSnapshotMergeStatus 4)
case $merge in
    0) merge_name=NONE ;;
    1) merge_name=UNKNOWN ;;
    2) merge_name=SNAPSHOTTED ;;
    3) merge_name=MERGING ;;
    4) merge_name=CANCELLED ;;
esac
for slot in 0 1; do
    bootable=$(scalar isSlotBootable 6 i32 "$slot")
    successful=$(scalar isSlotMarkedSuccessful 7 i32 "$slot")
    [[ $bootable == 0 || $bootable == 1 ]] || fail "slot $slot returned a non-boolean bootable value"
    [[ $successful == 0 || $successful == 1 ]] || fail "slot $slot returned a non-boolean successful value"
    if [[ $slot == 0 ]]; then
        bootable_a=$bootable successful_a=$successful
    else
        bootable_b=$bootable successful_b=$successful
    fi
done
[[ $(cat /proc/sys/kernel/random/boot_id) == "$boot" ]] || fail 'Android boot ID changed during query'

printf 'android_boot_id=%s\nservice=%s\ninterface_version=%s\nnumber_slots=%s\n' \
    "$boot" "$instance" "$version" "$slots"
printf 'current_slot=%s\ncurrent_slot_suffix=%s\nactive_boot_slot=%s\nsnapshot_merge_status=%s\n' \
    "$current" "$suffix" "$active" "$merge_name"
printf 'slot_0_bootable=%s\nslot_0_successful=%s\nslot_1_bootable=%s\nslot_1_successful=%s\n' \
    "$bootable_a" "$successful_a" "$bootable_b" "$successful_b"
