#!/system/bin/sh

hash_is() {
    local digest
    digest=$(sha256sum "$1" 2>/dev/null) || return 1
    [ "${digest%% *}" = "$2" ]
}

check_payload() {
    [ -f "$module/payload/mmga_mali_pidns.ko" ] && [ ! -L "$module/payload/mmga_mali_pidns.ko" ] &&
        (cd "$module/payload" && sha256sum -c SHA256SUMS)
}

host_abi_matches() {
    IFS="$(printf '\t')" read -r profile gpu product architecture model platform kernel driver \
        srcversion driver_note_sha abi_hashes <"$module/profile.tsv" || return 1
    [ "$profile" = opd2407-mt6897-r44-v1 ] && [ "$driver" = mali_kbase_mt6897_r44 ] || return 1
    driver_sys=$sys_modules/$driver
    [ "$(getprop ro.product.model)" = "$model" ] &&
        [ "$(getprop ro.board.platform)" = "$platform" ] &&
        [ "$(uname -m)" = "$architecture" ] && [ "$(uname -r)" = "$kernel" ] &&
        hash_is "$kernel_btf" "${abi_hashes#*:}" &&
        hash_is "$vendor_modules/$driver.ko" "${abi_hashes%%:*}"
}

driver_abi_matches() {
    [ "$(cat "$driver_sys/srcversion" 2>/dev/null)" = "$srcversion" ] &&
        hash_is "$driver_sys/notes/.note.gnu.build-id" "$driver_note_sha"
}

module_enabled() {
    [ -f "$module_root/module.prop" ] && [ ! -e "$module_root/disable" ] && [ ! -e "$module_root/remove" ]
}

legacy_enabled() {
    [ "$module_root" = "$module" ] || return 1
    [ -f "$legacy/service.sh" ] && [ ! -L "$legacy" ] &&
        [ ! -e "$legacy/disable" ] && [ ! -e "$legacy/remove" ] &&
        grep -qxF 'id=mmga_opd2407_panel' "$legacy/module.prop" 2>/dev/null
}

shim_active_matches() {
    hash_is "$shim_sys/notes/.note.gnu.build-id" "$shim_note_sha" &&
        [ "$(cat "$shim_sys/parameters/active" 2>/dev/null)" = Y ]
}

load_shim() {
    local attempt
    for attempt in $(seq 1 30); do
        [ ! -d "$shim_sys" ] && legacy_enabled || break
        module_enabled || return 0
        sleep 1
    done
    module_enabled || return 0
    if shim_active_matches; then
        report 'The verified Mali PID namespace adapter is already active.'
        return 0
    fi
    if [ ! -d "$shim_sys" ]; then
        if legacy_enabled; then
            report 'The active combined v1 module owns Mali adapter loading on this boot.'
            return 1
        fi
        if ! insmod "$module/payload/mmga_mali_pidns.ko" activate=1 &&
                [ ! -d "$shim_sys" ]; then
            report 'Could not load the Mali PID namespace adapter.'
            return 1
        fi
    fi
    for attempt in 1 2 3 4 5; do
        if shim_active_matches; then
            report 'The verified Mali PID namespace adapter is active.'
            return 0
        fi
        [ "$(cat "$shim_sys/initstate" 2>/dev/null)" = coming ] || break
        sleep 1
    done
    report 'The loaded Mali PID namespace adapter is inactive or its build differs.'
    return 1
}
