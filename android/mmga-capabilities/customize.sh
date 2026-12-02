#!/system/bin/sh

[ "$BOOTMODE" = true ] || abort '! Install from the running Android system.'
set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/boot-completed.sh" 0 0 0755
set_perm "$MODPATH/kbase-query" 0 0 0755
if (unset ASH_STANDALONE; /system/bin/sh "$MODPATH/record.sh" "$MODPATH"); then
    ui_print "- Compatibility report written to $MODPATH/capabilities.tsv"
    while IFS="$(printf '\t')" read -r name value; do
        case "$name" in
            adapter_profile|driver_candidate_deb|driver_selection) ui_print "- $name: $value";;
        esac
    done < "$MODPATH/capabilities.tsv"
else
    abort '! Could not produce the compatibility report.'
fi
