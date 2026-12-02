#!/system/bin/sh

if [ -n "${ASH_STANDALONE:-}" ]; then
    unset ASH_STANDALONE
    exec /system/bin/sh "$0" "$@"
fi

PATH=/system/bin:/system/xbin:/vendor/bin
export PATH
set -u
umask 077
module=${0%/*}
module_root=${MMGA_KSU_ROOT:-$module}
. "$module/adapter.sh"

vendor_modules=/vendor/lib/modules
kernel_btf=/sys/kernel/btf/vmlinux
sys_modules=/sys/module
shim_sys=$sys_modules/mmga_mali_pidns
shim_note_sha=33896046f680adbb3d2df6d08ce7decb939d846d54fc0c207a20cf4061b3f9ea
legacy=${module%/*}/mmga_opd2407_panel

report() {
    printf '%s\n' "$*"
    /system/bin/log -t mmga-kbase "$*" 2>/dev/null || :
}

[ "$(id -u)" = 0 ] || exit 1
case "$#:${1:-}" in
    0:) ;;
    1:--check-host)
        check_payload && host_abi_matches && driver_abi_matches &&
            { [ ! -d "$shim_sys" ] || shim_active_matches; }
        exit "$?"
        ;;
    *) exit 2 ;;
esac

module_enabled || exit 0
check_payload || { report 'The Mali PID namespace payload did not pass verification.'; exit 1; }
host_abi_matches || { report 'The Android kernel or vendor Mali ABI does not match the OPD2407 profile.'; exit 1; }
for attempt in $(seq 1 30); do
    [ ! -r "$driver_sys/notes/.note.gnu.build-id" ] || break
    module_enabled || exit 0
    sleep 2
done
driver_abi_matches || { report 'The loaded vendor Mali driver did not match the OPD2407 profile.'; exit 1; }
module_enabled || exit 0
load_shim
