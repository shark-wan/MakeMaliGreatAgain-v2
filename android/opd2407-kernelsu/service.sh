#!/system/bin/sh

# KernelSU invokes service.sh through BusyBox standalone ash. Use Android's
# system shell for Android commands, redirections and timed reads.
if [ -n "${ASH_STANDALONE:-}" ]; then
    unset ASH_STANDALONE
    exec /system/bin/sh "$0" "$@"
fi

PATH=/system/bin:/system/xbin:/vendor/bin
export PATH
umask 077
module=${0%/*}
. "$module/anland-identity.sh"
. "$module/common.sh"
. "$module/anland-lifecycle.sh"
start_anland_runtime

enabled() {
    test ! -e "$module/disable" && test ! -e "$module/remove"
}

boot_id=$(cat /proc/sys/kernel/random/boot_id) || exit 1
log "Starting for boot $boot_id"
host_abi_matches || { log "Unsupported Android kernel or vendor Mali ABI"; exit 1; }
(cd "$module/payload" && sha256sum -c SHA256SUMS) ||
    { log "Payload hash mismatch"; exit 1; }
for attempt in $(seq 1 30); do
    [ -r "$driver_sys/notes/.note.gnu.build-id" ] && break
    enabled || exit 0
    sleep 2
done
driver_abi_matches || { log "Loaded vendor Mali ABI could not be verified"; exit 1; }
if [ ! -d "$mali_module" ]; then
    insmod "$module/payload/mmga_mali_pidns.ko" activate=1 ||
        { log "Could not load the Mali PID namespace module"; exit 1; }
fi
[ "$(cat "$mali_module/parameters/active")" = Y ] ||
    { log "The Mali PID namespace module is inactive"; exit 1; }
log "Mali PID namespace fix active"

run_anland_service
log "Anland overlay stopped; the boot lease and Mali fix expire at reboot"
