#!/system/bin/sh

[ "$BOOTMODE" = true ] || abort '! Install from the running Android system.'
set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/container.name" 0 0 0600
set_perm "$MODPATH/boot-completed.sh" 0 0 0755
set_perm "$MODPATH/payload/termux-va" 0 0 0700
if ! (unset ASH_STANDALONE; /system/bin/sh "$MODPATH/boot-completed.sh" --check-host); then
    abort '! The Android host or bundled MediaCodec payload did not pass preflight.'
fi
ui_print "- MediaCodec target: $(cat "$MODPATH/container.name")"
