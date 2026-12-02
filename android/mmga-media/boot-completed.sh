#!/system/bin/sh

if [ -n "${ASH_STANDALONE:-}" ]; then
    unset ASH_STANDALONE
    exec /system/bin/sh "$0" "$@"
fi

PATH=/system/bin:/system/xbin:/vendor/bin
export PATH
umask 077
module=${0%/*}
module_root=${MMGA_KSU_ROOT:-$module}
. "$module/media-lifecycle.sh"
busybox=/data/adb/ksu/bin/busybox
payload=$module/payload/termux-va
runtime=$module/run
p010_config_dir=/data/adb/mmga-vaapi
protocol_hash=53c234e5e8472b6ac51c1ae1cab3fe06fad053beb8ebfd8977b010655bfdd3c3
staging=
daemon_pid=
endpoint_id=

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*"
}

enabled() {
    [ -f "$module_root/module.prop" ] && [ ! -e "$module_root/disable" ] && [ ! -e "$module_root/remove" ]
}

supervisor_active() {
    # Pass the pinned directory to awk even with mksh's close-on-exec default.
    awk '$1 == "State:" { live=($2 != "Z" && $2 != "X") } END { exit !live }' \
        /proc/self/fd/7/status 7<&7 2>/dev/null
}

container_pid() {
    local candidate
    candidate=$(timeout 4 "$cli" "--name=$container" pid 2>/dev/null) || return 1
    case "$candidate" in ''|0*|1|*[!0-9]*) return 1;; esac
    printf '%s\n' "$candidate"
}

matches_container() {
    local pid=$1 root marker checksum account
    root=/proc/$pid/root
    marker=$root/etc/mmga/vaapi-bridge-version
    pidns=$(readlink "/proc/$pid/ns/pid") || return 1
    [ -n "$pidns" ] && [ "$pidns" != "$(readlink /proc/1/ns/pid)" ] || return 1
    # Shared control traffic uses Unix sockets and the v2 rootfs uses host networking.
    [ "$(readlink "/proc/$pid/ns/net")" = "$(readlink /proc/1/ns/net)" ] || return 1
    [ -f "$marker" ] && [ ! -L "$marker" ] && [ ! -L "$root/etc/mmga" ] &&
        [ "$("$busybox" stat -c '%u:%a' "$marker")" = 0:644 ] || return 1
    checksum=$(sha256sum "$marker") || return 1
    [ "${checksum%% *}" = "$protocol_hash" ] || return 1
    [ -f "$root/run/droidspaces/container.config" ] || return 1
    awk '$4 == "/" && $5 == "/run" && $0 ~ / - tmpfs / { found=1 } END { exit !found }' \
        "/proc/$pid/mountinfo" || return 1
    [ ! -L "$root/run" ] && [ "$("$busybox" stat -c '%u:%a' "$root/run")" = 0:755 ] || return 1
    [ -f "$root/etc/passwd" ] && [ ! -L "$root/etc/passwd" ] || return 1
    account=$(awk -F: '$1 == "MMGA" { matches++; uid=$3; gid=$4 }
        END {if (matches != 1 || uid !~ /^[1-9][0-9]*$/ || gid !~ /^[1-9][0-9]*$/ ||
                 uid < 1000 || gid < 1000 || uid >= 4294967295 || gid >= 4294967295) exit 1
             print uid ":" gid}' "$root/etc/passwd") || return 1
    client=${account#*:}
}

check_host() {
    [ "$(id -u)" = 0 ] && [ -x "$busybox" ] || return 1
    case "$(getprop ro.product.cpu.abilist64)" in
        arm64-v8a|arm64-v8a,*|*,arm64-v8a|*,arm64-v8a,*) ;;
        *) log 'The bundled MediaCodec daemon requires ARM64 Android.'; return 1;;
    esac
    local sdk
    sdk=$(getprop ro.build.version.sdk)
    case "$sdk" in ''|*[!0-9]*) return 1;; esac
    [ "$sdk" -ge 29 ] || { log 'MediaCodec daemon requires Android API 29 or newer.'; return 1; }
    [ -x "$payload" ] && [ -f "$module/container.name" ] &&
        [ ! -L "$module/container.name" ] && [ "$("$busybox" stat -c '%u:%a' "$module/container.name")" = 0:600 ] ||
        return 1
    container=$(cat "$module/container.name") || return 1
    case "$container" in
        [a-zA-Z0-9]*) ;;
        *) log 'An explicit Droidspaces name is required.'; return 1;;
    esac
    case "$container" in *[!a-zA-Z0-9_-]*) log 'Invalid Droidspaces name.'; return 1;; esac
    (cd "$module/payload" && sha256sum -c SHA256SUMS)
}

select_decode_mode() {
    unset TERMUX_VA_HEVC_P010_DECODER
    local config=$p010_config_dir/hevc-p010 marker=$module/payload/hevc-p010
    [ -e "$config" ] || return 0
    if [ ! -L "$p010_config_dir" ] && [ ! -L "$config" ] &&
        [ "$("$busybox" stat -c '%u:%g:%a' "$p010_config_dir")" = 0:0:700 ] &&
        [ -f "$config" ] && [ "$("$busybox" stat -c '%u:%g:%a:%s' "$config")" = 0:0:600:2 ] &&
        printf '1\n' | "$busybox" cmp -s - "$config" && [ -f "$marker" ] && [ ! -L "$marker" ] &&
        [ "$(getprop ro.product.model)" = OPD2407 ] &&
        [ "$(getprop ro.build.version.sdk)" = 36 ] &&
        [ "$(getprop ro.build.fingerprint)" = 'OnePlus/OPD2407/OP615AL1:16/UKQ1.231108.001/V.56a94d5-33cc06a:user/release-keys' ]; then
        export TERMUX_VA_HEVC_P010_DECODER=c2.mtk.hevc.decoder
    else
        log 'HEVC P010 configuration, payload or Android build is ineligible. Starting NV12.'
    fi
}

find_cli() {
    for cli in /data/local/Droidspaces/bin/droidspaces /data/local/droidspaces/bin/droidspaces; do
        [ ! -x "$cli" ] || return 0
    done
    return 1
}

case "$#" in
    0) ;;
    1)
        case "$1" in
            --check-host) check_host; exit "$?";;
            --probe)
                check_host && find_cli && pid=$(container_pid) || exit 1
                matches_container "$pid" || { log "$container is not a matching MMGA v2 runtime."; exit 1; }
                log "MMGA v2 runtime ready on $container (PID $pid, client GID $client)."
                select_decode_mode
                log "Configured HEVC P010 decoder: ${TERMUX_VA_HEVC_P010_DECODER:-disabled}."
                exit 0;;
            *) exit 2;;
        esac;;
    *) exit 2;;
esac

enabled || exit 0
check_host || exit 1
mkdir -p -m 0700 "$runtime" || exit 1
exec 7<"/proc/$$" || exit 1
exec 9>"$runtime/service.lock" || exit 1
lock_checks=60
until flock -n 9 9>&9; do
    [ "$lock_checks" -gt 0 ] || exit 0
    sleep 0.2
    lock_checks=$((lock_checks - 1))
done
exec >"$runtime/service.log" 2>&1
trap 'exit 0' HUP INT TERM
select_decode_mode
log "Configured HEVC P010 decoder: ${TERMUX_VA_HEVC_P010_DECODER:-disabled}."
log "Waiting for $container on boot $(cat /proc/sys/kernel/random/boot_id)."
while enabled; do
    if [ "$(getprop sys.boot_completed)" = 1 ] && find_cli; then
        pid=$(container_pid) || pid=
        if [ -n "$pid" ]; then
            serve_container "$pid" &
            wait "$!" || :
        fi
    fi
    sleep 2
done
