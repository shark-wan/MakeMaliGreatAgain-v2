#!/system/bin/sh

. "$MODPATH/anland-identity.sh"
. "$MODPATH/common.sh"

[ "$BOOTMODE" = true ] || abort "! Install on the running OPD2407 from KernelSU Manager."
ui_print "- Checking the OPD2407 kernel and Mali ABI"
host_abi_matches || abort "! Unsupported OPD2407 kernel or vendor Mali build."
driver_abi_matches || abort "! The loaded Mali driver does not match this module."
(cd "$MODPATH/payload" && sha256sum -c SHA256SUMS) ||
    abort "! Module payload failed its SHA-256 checks."
set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/post-fs-data.sh" 0 0 0755
set_perm "$MODPATH/boot-completed.sh" 0 0 0755
set_perm "$MODPATH/action.sh" 0 0 0755
set_perm "$MODPATH/payload/termux-va" 0 0 0700

active=/data/adb/modules/mmga_opd2407_panel
legacy=/data/adb/modules/mmga_opd2407_vaapi
config=
if is_module_directory "$active" mmga_opd2407_panel; then
    config=$active
    for setting in disable no-anland-144hz no-vaapi; do
        if is_module_file "$active/$setting"; then
            touch "$MODPATH/$setting" || abort "! Could not preserve $setting."
        fi
    done
fi

if { [ -z "$config" ] || ! is_module_file "$config/boot-completed.sh"; } &&
        is_module_directory "$legacy" mmga_opd2407_vaapi; then
    config=$legacy
    if is_module_file "$legacy/disable" || is_module_file "$legacy/remove"; then
        touch "$MODPATH/no-vaapi" || abort '! Could not preserve the disabled MediaCodec setting.'
    fi
fi
if [ -n "$config" ] && is_module_file "$config/container.name"; then
    container_name=$(cat "$config/container.name") || abort '! Could not read container.name.'
    is_container_name "$container_name" || abort '! Invalid container.name in the existing module.'
    printf '%s\n' "$container_name" >"$MODPATH/container.name" ||
        abort '! Could not preserve container.name.'
fi
