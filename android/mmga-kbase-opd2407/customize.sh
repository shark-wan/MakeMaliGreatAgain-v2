#!/system/bin/sh

[ "$BOOTMODE" = true ] || abort '! Install from the running Android system.'
set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/service.sh" 0 0 0755
if ! (unset ASH_STANDALONE; /system/bin/sh "$MODPATH/service.sh" --check-host); then
    abort '! The OPD2407 kernel, Mali driver or payload did not pass preflight.'
fi
ui_print "- OPD2407 Mali PID namespace adapter passed preflight."
