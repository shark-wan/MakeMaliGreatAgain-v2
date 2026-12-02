#!/system/bin/sh

[ "$BOOTMODE" = true ] || abort '! Install from the running Android system.'
set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/service.sh" 0 0 0755
if ! (unset ASH_STANDALONE; /system/bin/sh "$MODPATH/service.sh" --check-host); then
    abort '! Anland 5.24 or the bundled JNI failed preflight.'
fi

for previous in /data/adb/modules/mmga_anland_consumer /data/adb/modules/mmga_opd2407_panel; do
    setting=$previous/no-anland-144hz
    if [ -f "$setting" ] && [ ! -L "$setting" ]; then
        touch "$MODPATH/no-anland-144hz" || abort '! Could not preserve no-anland-144hz.'
        break
    fi
done
ui_print '- Anland 5.24 and JNI verified. The module starts at reboot.'
ui_print '- Disable any active MMGA OPD2407 combined module before rebooting.'
