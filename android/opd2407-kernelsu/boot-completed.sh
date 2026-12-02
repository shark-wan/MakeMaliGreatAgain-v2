#!/system/bin/sh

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
. "$module/media-lifecycle.sh"
legacy=${module%/*}/mmga_opd2407_vaapi
cli=/data/local/Droidspaces/bin/droidspaces
payload=$module/payload/termux-va
runtime=$module/run/media
container=mmgakdefull
client=9000
notice_hash=78082ab4ef3e9758c615c5df6bedd43673264179c77bf9b26f6ffe4481cc77d5
staging=
daemon_pid=
endpoint_id=

[ "$(id -u)" = 0 ] && [ "$(getprop ro.product.model)" = OPD2407 ] && [ -x "$busybox" ] || exit 1
mkdir -p -m 0700 "$module/run" "$runtime" || exit 1
exec 7<"/proc/$$" || exit 1
exec 9>"$runtime/service.lock" || exit 1
# A previous worker may still be closing the daemon and its socket.
lock_checks=60
until flock -n 9 9>&9; do
    [ "$lock_checks" -gt 0 ] || exit 0
    sleep 0.2
    lock_checks=$((lock_checks - 1))
done
exec >"$runtime/service.log" 2>&1

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*"
}

module_enabled() {
    [ -f "$module/module.prop" ] && [ ! -e "$module/disable" ] && [ ! -e "$module/remove" ]
}

enabled() {
    module_enabled && [ ! -e "$module/no-vaapi" ]
}

supervisor_active() {
    # Pass the pinned supervisor directory to awk even with mksh's close-on-exec default.
    awk '$1 == "State:" { live=($2 != "Z" && $2 != "X") } END { exit !live }' \
        /proc/self/fd/7/status 7<&7 2>/dev/null
}

prepare_android_share() {
    local downloads=/data/media/0/Download share
    share=$downloads/MMGA
    [ -d "$downloads" ] && [ ! -L "$downloads" ] && [ ! -L "$share" ] || return 1
    if [ ! -e "$share" ]; then
        mkdir -m 0700 "$share" || return 1
        chown 1023:1023 "$share" && chmod 2770 "$share" && restorecon "$share" || {
            rmdir "$share" 2>/dev/null || :
            return 1
        }
    fi
    [ -d "$share" ] && [ "$("$busybox" stat -c '%a:%u:%g' "$share")" = 2770:1023:1023 ]
}

container_pid() {
    local candidate
    candidate=$(timeout 4 "$cli" "--name=$container" pid 2>/dev/null) || return 1
    case "$candidate" in ''|0*|1|*[!0-9]*) return 1;; esac
    printf '%s\n' "$candidate"
}

matches_container() {
    local pid=$1 root checksum
    root=/proc/$pid/root
    pidns=$(readlink "/proc/$pid/ns/pid") || return 1
    [ -n "$pidns" ] && [ "$pidns" != "$(readlink /proc/1/ns/pid)" ] || return 1
    checksum=$(sha256sum "$root/usr/share/doc/mmga-kde-full/GOLD-NOTICE") || return 1
    [ "${checksum%% *}" = "$notice_hash" ] || return 1
    [ -f "$root/run/droidspaces/container.config" ] || return 1
    grep -q '^mmga:[^:]*:9000:9000:' "$root/etc/passwd" || return 1
    # Use only the guest runtime tmpfs. Pin it by fd before making any changes.
    awk '$4 == "/" && $5 == "/run" && $0 ~ / - tmpfs / { found=1 } END { exit !found }' \
        "/proc/$pid/mountinfo" || return 1
    [ ! -L "$root/run" ] && [ "$("$busybox" stat -c '%u:%a' "$root/run")" = 0:755 ]
}

if [ -e "$module/container.name" ]; then
    container=$(cat "$module/container.name") || exit 1
fi
is_container_name "$container" || { log 'Invalid container.name.'; exit 1; }
if is_module_directory "$legacy" mmga_opd2407_vaapi && [ ! -e "$legacy/disable" ]; then
    log 'The legacy MMGA MediaCodec module is still enabled. Disable it and reboot.'
    exit 1
fi
(cd "$module/payload" && sha256sum -c SHA256SUMS) || exit 1
trap 'exit 0' HUP INT TERM
log "Waiting for $container on boot $(cat /proc/sys/kernel/random/boot_id)."
share_ready=0
while module_enabled; do
    if [ "$share_ready" = 0 ] && [ "$(getprop sys.boot_completed)" = 1 ]; then
        if prepare_android_share; then
            share_ready=1
            log 'Android Download/MMGA share is ready.'
        fi
    fi
    if enabled && [ "$(getprop sys.boot_completed)" = 1 ] && [ -x "$cli" ]; then
        pid=$(container_pid) || pid=
        if [ -n "$pid" ]; then
            serve_container "$pid" &
            wait "$!" || :
        fi
    fi
    sleep 2
done
