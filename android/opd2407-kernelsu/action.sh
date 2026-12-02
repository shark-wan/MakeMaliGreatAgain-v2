#!/system/bin/sh

# KernelSU runs module actions through BusyBox standalone ash. Use Android's
# system shell for commands and process inspection.
if [ -n "${ASH_STANDALONE:-}" ]; then
    unset ASH_STANDALONE
    exec /system/bin/sh "$0" "$@"
fi

PATH=/system/bin:/system/xbin:/vendor/bin
export PATH
umask 077

MODDIR=${0%/*}
module=$MODDIR
. "$module/anland-identity.sh"
. "$module/common.sh"

cli=/data/local/Droidspaces/bin/droidspaces
container=mmgakdefull
runtime=$module/run

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*" | tee -a "$runtime/recovery.log"
}

container_pid() {
    local candidate status
    candidate=$(timeout 5 "$cli" "--name=$container" pid 2>/dev/null 9>&-)
    status=$?
    [ "$status" = 1 ] && [ "$candidate" = NONE ] && return 1
    [ "$status" = 0 ] || return 2
    case "$candidate" in
        ''|0*|1|*[!0-9]*) return 2 ;;
    esac
    printf '%s\n' "$candidate"
}

process_start_time() {
    awk '{ sub(/^.*\) /, ""); print $20 }' "/proc/$1/stat" 2>/dev/null
}

desktop_identity() {
    timeout 5 "$cli" "--name=$container" run -- /bin/sh -c '
        service=mmga-droidspaces-desktop.service
        test -S /run/display.sock &&
            test -S /run/mmga-droidspaces-desktop/wayland/wayland-0 &&
            systemctl is-active --quiet "$service" || exit 1
        group=$(systemctl show --property=ControlGroup --value "$service") || exit 1
        case "$group" in
            /*/"$service") ;;
            *) exit 1 ;;
        esac
        for pid in $(pgrep -x kwin_wayland); do
            test "/proc/$pid/exe" -ef /usr/bin/kwin_wayland || continue
            read -r stat < "/proc/$pid/stat" || continue
            set -- ${stat##*) }
            test "$#" -ge 20 || continue
            case "$1" in Z|X|x) continue ;; esac
            while IFS= read -r membership; do
                case "$membership" in
                    "0::$group"|"0::$group/"*)
                        printf "%s:%s\n" "$pid" "${20}"
                        exit 0
                        ;;
                esac
            done < "/proc/$pid/cgroup"
        done
        exit 1
    ' </dev/null 2>/dev/null 9>&-
}

wayland_roundtrip() {
    timeout 8 "$cli" "--name=$container" run -- /bin/sh -c '
        export XDG_RUNTIME_DIR=/run/mmga-droidspaces-desktop/wayland
        export WAYLAND_DISPLAY=wayland-0
        timeout --kill-after=1s 3s setpriv --reuid=mmga --regid=mmga --init-groups \
            --no-new-privs -- wayland-info >/dev/null 2>&1
        case "$?" in
            0) printf "responsive\n" ;;
            124) printf "pending\n" ;;
            *) exit 1 ;;
        esac
    ' </dev/null 2>/dev/null 9>&-
}

uptime_seconds() {
    local uptime rest
    read -r uptime rest </proc/uptime || return 1
    printf '%s\n' "${uptime%%.*}"
}

case "$(id -u)" in
    0) ;;
    *) printf 'Run this action from KernelSU Manager as root.\n' >&2; exit 1 ;;
esac

if [ "$(getprop ro.product.model)" != OPD2407 ] || ! host_abi_matches; then
    printf 'This action supports the verified OPD2407 host build only.\n' >&2
    exit 2
fi

if ! is_module_directory "$module" mmga_opd2407_panel ||
        [ -e "$module/disable" ] || [ -e "$module/remove" ]; then
    printf 'The active MMGA OPD2407 KernelSU module is unavailable.\n' >&2
    exit 1
fi

if [ -e "$module/container.name" ]; then
    container=$(cat "$module/container.name") || exit 1
fi
is_container_name "$container" || {
    printf 'The configured Droidspaces container name is invalid.\n' >&2
    exit 1
}
[ -x "$cli" ] || {
    printf 'Droidspaces CLI is unavailable.\n' >&2
    exit 1
}

mkdir -p -m 0700 "$runtime" || exit 1
exec 9>"$runtime/recovery.lock" || exit 1
flock -n 9 9>&9 || {
    printf 'A container recovery is already running.\n' >&2
    exit 1
}

old_pid=$(container_pid)
case "$?" in
    0|1) ;;
    *) log "Could not determine the state of Droidspaces container $container."; exit 1 ;;
esac
old_start=
if [ -n "$old_pid" ]; then
    old_start=$(process_start_time "$old_pid")
    [ -n "$old_start" ] || {
        log 'Could not inspect the running container process.'
        exit 1
    }
    log "Restarting Droidspaces container $container (PID $old_pid)."
    timeout 240 "$cli" "--name=$container" restart 9>&- || {
        log 'Droidspaces restart command failed.'
        exit 1
    }
else
    log "Starting Droidspaces container $container."
    timeout 240 "$cli" "--name=$container" start 9>&- || {
        log 'Droidspaces start command failed.'
        exit 1
    }
fi

deadline=$(uptime_seconds) || exit 1
deadline=$((deadline + 90))
desktop=
while now=$(uptime_seconds) && [ "$now" -lt "$deadline" ]; do
    new_pid=$(container_pid) || new_pid=
    if [ -n "$new_pid" ]; then
        new_start=$(process_start_time "$new_pid")
        if [ -n "$new_start" ] &&
                { [ "$new_pid" != "$old_pid" ] || [ "$new_start" != "$old_start" ]; }; then
            desktop=$(desktop_identity) || desktop=
            [ -z "$desktop" ] || break
        fi
    fi
    sleep 1
done

if [ -z "$desktop" ]; then
    log "Droidspaces container $container did not start KWin with both display sockets."
    exit 1
fi

# KWin can wait for its first Anland consumer before servicing Wayland requests.
roundtrip=$(wayland_roundtrip) || roundtrip=
if [ "$(container_pid)" != "$new_pid" ] ||
        [ "$(process_start_time "$new_pid")" != "$new_start" ] ||
        [ "$(desktop_identity)" != "$desktop" ]; then
    log "Droidspaces container $container or its KDE desktop changed during recovery."
    exit 1
fi

case "$roundtrip" in
    responsive)
        log "Droidspaces container $container has a responsive KDE Wayland session (PID $new_pid)."
        ;;
    pending)
        log "KWin in Droidspaces container $container is ready for Anland to connect (PID $new_pid). Wayland response is still pending."
        ;;
    *)
        log "Wayland probe failed in Droidspaces container $container."
        exit 1
        ;;
esac
log 'Open Anland from the Droidspaces panel to reconnect the desktop.'
