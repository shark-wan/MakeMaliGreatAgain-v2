#!/system/bin/sh

module=${0%/*}
. "$module/anland-identity.sh"
. "$module/common.sh"
legacy=${module%/*}/mmga_opd2407_vaapi

# KernelSU activates staged modules before this stage and runs their service
# scripts later. Leaving the disabled entry also preserves its rollback data.
if is_module_directory "$legacy" mmga_opd2407_vaapi &&
        [ ! -e "$legacy/disable" ] && [ ! -L "$legacy/disable" ]; then
    touch "$legacy/disable"
fi
