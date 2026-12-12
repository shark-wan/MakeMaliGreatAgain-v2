#!/system/bin/sh

PATH=/system/bin:/system/xbin:/vendor/bin
export PATH

[ "$(id -u)" = 0 ] || { printf '%s\n' 'Root is required for the Android capability probe.' >&2; exit 1; }
set -eu

# Android mksh has a built-in print, but printf can be a separate process.
emit() {
    local value=${2:-unavailable}
    case "$value" in
        *[[:cntrl:]]*) value=$(printf '%s' "$value" | tr '\t\r\n' '   ') ;;
    esac
    if [ -n "${KSH_VERSION:-}" ]; then
        print -r -- "$1	$value"
    else
        printf '%s\t%s\n' "$1" "$value"
    fi
}

read_text() {
    cat "$1" 2>/dev/null || true
}

hash_file() {
    local check
    [ -r "$1" ] || return 0
    check=$(sha256sum "$1" 2>/dev/null) || return 0
    printf '%s' "${check%% *}"
}

model=$(getprop ro.product.model)
platform=$(getprop ro.board.platform)
kernel=$(uname -r)
architecture=$(uname -m)
gpu=
gpuinfo=
gpu_name=
gpu_product=
gpu_arch=
driver=
srcversion=
build_note=
vendor_module_hash=
btf_hash=
node_count=0
for node in /dev/mali*; do
    [ -c "$node" ] || continue
    node_count=$((node_count + 1))
    gpu=$node
done

if [ "$node_count" = 1 ]; then
    device=/sys/class/misc/${gpu##*/}/device
    gpuinfo=$(read_text "$device/gpuinfo")
    gpu_name=${gpuinfo%% *}
    gpu_product=${gpuinfo##* }
    case "$gpu_product" in
        0x[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f])
            gpu_product=0x$(printf '%s' "${gpu_product#0x}" | tr '[:lower:]' '[:upper:]')
            # Modern Mali product IDs encode the architecture in the high nibble.
            arch_hex=$(printf '%.1s' "${gpu_product#0x}")
            gpu_arch=$(printf '%d' "0x$arch_hex")
            ;;
        *) gpu_product= ;;
    esac
    module=$(readlink -f "$device/driver/module" 2>/dev/null) || module=
    case "$module" in
        /sys/module/*)
            driver=${module##*/}
            srcversion=$(read_text "$module/srcversion")
            build_note=$(hash_file "$module/notes/.note.gnu.build-id")
            for tree in /vendor/lib/modules /vendor_dlkm/lib/modules /odm/lib/modules /odm_dlkm/lib/modules; do
                for suffix in .ko .ko.zst .ko.xz .ko.gz; do
                    file=$tree/$driver$suffix
                    [ -r "$file" ] || continue
                    vendor_module_hash=$(hash_file "$file")
                    [ -z "$vendor_module_hash" ] || break 2
                done
            done
            ;;
    esac
    btf_hash=$(hash_file /sys/kernel/btf/vmlinux)
else
    gpu=
fi

droidspaces=unavailable
for bin in /data/local/Droidspaces/bin/droidspaces /data/local/droidspaces/bin/droidspaces; do
    if [ -x "$bin" ]; then droidspaces=$bin; break; fi
done

anland=missing
anland_hash=
apk_paths=$(timeout 5 cmd package path --user 0 com.anland.consumer 2>/dev/null) || apk_paths=
apk=$(printf '%s\n' "$apk_paths" | sed -n '/^package:\/data\/app\/.*\/base\.apk$/s/^package://p')
case "$apk" in
    /data/app/*/base.apk) anland=installed; anland_hash=$(hash_file "$apk");;
esac
codec=undetected
if timeout 5 service check android.hardware.media.c2.IComponentStore/default 2>/dev/null | grep -q ': found$'; then
    codec=codec2-aidl
elif timeout 5 lshal -i 2>/dev/null | grep -q '^android\.hardware\.media\.c2@[^:]*::IComponentStore/default$'; then
    codec=codec2-hidl
elif timeout 5 service check media.codec 2>/dev/null | grep -q ': found$'; then
    codec=media-codec-binder
fi

emit schema mmga-android-capabilities-v1
emit model "$model"
emit platform "$platform"
emit soc "$(getprop ro.soc.model)"
emit android_sdk "$(getprop ro.build.version.sdk)"
emit architecture "$architecture"
emit kernel_release "$kernel"
emit selinux "$(getenforce 2>/dev/null || true)"
emit mali_char_device_count "$node_count"
emit mali_char_device "$gpu"
emit mali_gpuinfo "$gpuinfo"
emit mali_gpu_name "$gpu_name"
emit mali_gpu_product "$gpu_product"
emit mali_gpu_arch "$gpu_arch"
kbase_report=
case "$gpu" in
    /dev/mali[0-7])
        if [ -n "${1:-}" ] && [ -x "$1" ]; then
            kbase_report=$(timeout 5 "$1" "$gpu") || kbase_report=
        fi
        ;;
esac
if [ -n "$kbase_report" ]; then
    printf '%s\n' "$kbase_report"
else
    emit android_page_size ''
    emit kbase_query unprobed
    emit kbase_api ''
    emit kbase_uapi ''
fi
emit kbase_module "$driver"
emit kbase_srcversion "$srcversion"
emit kbase_build_note_sha256 "$build_note"
emit kbase_vendor_module_sha256 "$vendor_module_hash"
emit kernel_btf_sha256 "$btf_hash"
emit existing_mmga_pidns_active "$(read_text /sys/module/mmga_mali_pidns/parameters/active)"
emit droidspaces_binary "$droidspaces"
emit anland_package "$anland"
emit anland_base_apk_sha256 "$anland_hash"
emit mediacodec_service "$codec"
