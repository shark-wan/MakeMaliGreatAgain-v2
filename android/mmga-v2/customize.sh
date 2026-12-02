#!/system/bin/sh

[ "$BOOTMODE" = true ] || abort '! Install from the running Android system.'
export MMGA_KSU_ROOT=$MODPATH
. "$MODPATH/lifecycle.sh"
if conflict=$(mmga_conflicting_module /data/adb/modules /data/adb/modules_update); then
    abort "! Remove or disable $conflict before installing MMGA v2."
fi

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/boot-completed.sh" 0 0 0755
set_perm "$MODPATH/components/capabilities/kbase-query" 0 0 0755
set_perm "$MODPATH/components/media/container.name" 0 0 0600
set_perm "$MODPATH/components/media/payload/termux-va" 0 0 0700

unset ASH_STANDALONE
parts=$MODPATH/components
/system/bin/sh "$parts/capabilities/record.sh" "$parts/capabilities" ||
    abort '! Could not record Android capabilities.'
grep -qxF "$(printf 'adapter_profile\topd2407-mt6897-r44-v1')" "$parts/capabilities/capabilities.tsv" &&
    grep -qxF "$(printf 'driver_selection\tguest-validation-required')" "$parts/capabilities/capabilities.tsv" ||
    abort '! The Android capability report did not match the release profile and Mesa package.'
/system/bin/sh "$parts/kbase/service.sh" --check-host || abort '! OPD2407 Kbase preflight failed.'
/system/bin/sh "$parts/anland/service.sh" --check-host || abort '! Original Anland 5.24 preflight failed.'
/system/bin/sh "$parts/media/boot-completed.sh" --check-host || abort '! MediaCodec preflight failed.'

opt_out=/data/adb/modules/mmga_v2/components/anland/no-anland-144hz
if [ -f "$opt_out" ] && [ ! -L "$opt_out" ]; then
    touch "$parts/anland/no-anland-144hz" || abort '! Could not preserve the Anland refresh-rate setting.'
fi
ui_print '- OPD2407 Android, Kbase, Anland 5.24 and MediaCodec preflights passed.'
ui_print "- MediaCodec target: $(cat "$parts/media/container.name")"
ui_print '- Reboot to activate MMGA v2.'
