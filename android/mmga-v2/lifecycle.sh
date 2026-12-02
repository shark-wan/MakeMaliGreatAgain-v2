#!/system/bin/sh

mmga_conflicting_module() {
    local installed=$1 staged=${2:-} id
    for id in mmga_opd2407_panel mmga_opd2407_vaapi mmga_capabilities \
        mmga_kbase_opd2407 mmga_anland_consumer mmga_media; do
        if { [ -d "$installed/$id" ] && [ ! -e "$installed/$id/disable" ] &&
            [ ! -e "$installed/$id/remove" ]; } || { [ -n "$staged" ] && [ -d "$staged/$id" ] &&
            [ ! -e "$staged/$id/disable" ] && [ ! -e "$staged/$id/remove" ]; }; then
            printf '%s\n' "$id"
            return 0
        fi
    done
    return 1
}

mmga_v2_enabled() {
    [ -f "$MMGA_KSU_ROOT/module.prop" ] && [ ! -e "$MMGA_KSU_ROOT/disable" ] &&
        [ ! -e "$MMGA_KSU_ROOT/remove" ]
}
