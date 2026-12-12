#!/system/bin/sh

# The caller supplies matches_container, enabled, cli and container.
staging=
daemon_pid=
endpoint_id=

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*"
}

lock_bridge() {
    local attempts=60
    exec 7<"/proc/$$" || exit 1
    exec 9>"$runtime/service.lock" || exit 1
    # A previous worker may still be closing the daemon and its socket.
    until flock -n 9 9>&9; do
        [ "$attempts" -gt 0 ] || exit 0
        sleep 0.2
        attempts=$((attempts - 1))
    done
    exec >"$runtime/service.log" 2>&1
}

supervisor_active() {
    # Read through the pinned directory in this shell. A reused PID is not
    # the original supervisor, and mksh closes fd 7 on external commands.
    local key state rest
    while read -r key state rest; do
        if [ "$key" = State: ]; then
            case "$state" in ''|Z|X) return 1;; *) return 0;; esac
        fi
    done 2>/dev/null </proc/self/fd/7/status
    return 1
}

read_container_pid() {
    bridge_pid=$(timeout 4 "$cli" "--name=$container" pid 2>/dev/null) || return 1
    case "$bridge_pid" in ''|0*|1|*[!0-9]*) return 1;; esac
}

same_runtime() {
    [ "$run_path" -ef "/proc/$1/root/run" ] && [ "$pidns" = "$(readlink "/proc/$1/ns/pid")" ]
}

daemon_active() {
    [ -n "$daemon_pid" ] && [ "/proc/$daemon_pid/exe" -ef "$payload" ]
}

stop_bridge() {
    if [ -n "$endpoint_id" ] && [ ! -L "$endpoint" ] &&
        [ "$("$busybox" stat -c '%d:%i' "$endpoint" 2>/dev/null)" = "$endpoint_id" ]; then
        # Restore the original pathname used by Termux:VA for unlink at exit.
        "$busybox" mv -T "$endpoint" "$staging/socket" || log 'Could not detach the VA-API endpoint.'
    fi
    endpoint_id=
    # Closing the listener precedes removing the socket and its directory.
    if daemon_active; then
        kill -TERM "$daemon_pid" 2>/dev/null || :
        local attempts=30
        while daemon_active && [ "$attempts" -gt 0 ]; do
            sleep 0.2
            attempts=$((attempts - 1))
        done
        if daemon_active; then
            kill -KILL "$daemon_pid" 2>/dev/null || :
        fi
    fi
    if [ -n "$daemon_pid" ]; then
        wait "$daemon_pid" 2>/dev/null || :
        daemon_pid=
    fi
    if [ -n "$staging" ]; then
        rm -f -- "$staging/socket/termux-va.sock" "$staging/socket/termux-va.sock.lock"
        rmdir -- "$staging/socket" "$staging" 2>/dev/null || :
        staging=
    fi
}

start_bridge() {
    local pid=$1 attempts=50
    matches_container "$pid" && same_runtime "$pid" || return 1
    if [ -e "$endpoint" ] || [ -L "$endpoint" ]; then
        log 'The guest VA-API socket directory is already in use.'
        return 1
    fi
    staging=$(mktemp -d "$run_path/.mmga-vaapi.XXXXXX") || return 1
    mkdir -m 0700 "$staging/socket" || return 1
    # Termux:VA sets the inner endpoint's mode to 0666 first. Keep that path
    # behind the private parent until the final ownership and modes are set.
    "$payload" --sock "$staging/socket" -t </dev/null >"$runtime/daemon.log" 2>&1 7<&- 9>&- &
    daemon_pid=$!
    while [ "$attempts" -gt 0 ] && enabled && supervisor_active && kill -0 "$daemon_pid" 2>/dev/null; do
        if grep -Fq 'listening endpoint:' "$runtime/daemon.log"; then
            break
        fi
        sleep 0.2
        attempts=$((attempts - 1))
    done
    if ! daemon_active || ! grep -Fq 'listening endpoint:' "$runtime/daemon.log"; then
        log 'Termux:VA did not open its socket.'
        tail -n 15 "$runtime/daemon.log"
        return 1
    fi
    [ -S "$staging/socket/termux-va.sock" ] && enabled && supervisor_active && same_runtime "$pid" || return 1
    chown "0:$client" "$staging/socket" "$staging/socket/termux-va.sock" &&
        chmod 0750 "$staging/socket" && chmod 0660 "$staging/socket/termux-va.sock" || return 1
    endpoint_id=$("$busybox" stat -c '%d:%i' "$staging/socket") || return 1
    "$busybox" mv -T "$staging/socket" "$endpoint" || return 1
    log "MediaCodec available for $container (PID $pid)."
}

serve_container() {
    local pid=$1 worker_pid run_path endpoint
    exec 8<"/proc/$pid/root/run" || return 1
    # The read builtin sees the worker's PID. In mksh, $$ still names the supervisor.
    IFS=' ' read -r worker_pid _ </proc/self/stat || return 1
    run_path=/proc/$worker_pid/fd/8
    endpoint=$run_path/mmga-vaapi
    trap stop_bridge EXIT
    trap 'exit 0' HUP INT TERM
    if supervisor_active && start_bridge "$pid"; then
        while enabled && supervisor_active && daemon_active && same_runtime "$pid" &&
              read_container_pid && [ "$bridge_pid" = "$pid" ]; do
            sleep 2
        done
        log "MediaCodec stopped for $container (PID $pid)."
    fi
    # Run the EXIT trap before this worker loses the guest runtime fd.
    exit 0
}
