#!/usr/bin/env bash
# Shared by host-side v2 runners after validating the container name.
mmga_scripts=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
source "$mmga_scripts/opd2407-fault-boot.sh"

device() {
    local limit=$1 command=$2
    if [[ ${remote_uid%$'\r'} != 0 ]]; then
        command="su -c '${command//\'/\'\\\'\'}'"
    fi
    timeout -k 2s "$limit" "${adb[@]}" "$command"
}

guest() {
    device "$1" "$cli --name=$container --user=root --stdin run -- /bin/bash -s -- ${2:-}"
}

mmga_connect() {
    local report=${1:-}
    if [[ -n $report ]]; then
        timeout -k 2s 25s "$mmga_scripts/mmga-v2-probe.sh" "$serial" >"$report"
    elif [[ $serial == *:* ]]; then
        timeout 8s adb connect "$serial"
    fi
    adb=(adb -s "$serial" shell -T)
    remote_uid=$(timeout 8s "${adb[@]}" 'id -u')
    if [[ -n $report ]]; then
        cli=$(awk -F '\t' '$1 == "droidspaces_binary" {print $2}' "$report")
    else
        cli=$(device 8s 'for path in /data/local/Droidspaces/bin/droidspaces /data/local/droidspaces/bin/droidspaces; do
            if test -x "$path"; then echo "$path"; break; fi
        done')
    fi
    case $cli in
        /data/local/Droidspaces/bin/droidspaces|/data/local/droidspaces/bin/droidspaces) ;;
        *) printf 'Droidspaces CLI unavailable.\n' >&2; return 1 ;;
    esac
}

# Collect all three identities in one ADB round trip, including on cleanup.
mmga_container_identity() {
    device 5s '/system/bin/sh -s' <<ANDROID
set -e
boot=\$(cat /proc/sys/kernel/random/boot_id)
pid=\$("$cli" --name="$container" pid)
case "\$pid" in ''|0*|1|*[!0-9]*) exit 1;; esac
ns=\$(stat -Lc %i "/proc/\$pid/ns/pid")
printf '%s %s %s\\n' "\$boot" "\$pid" "\$ns"
ANDROID
}

mmga_track_container() {
    local identity
    identity=$(mmga_container_identity) || return 1
    [[ $identity =~ ^([^[:space:]]+)\ ([1-9][0-9]*)\ ([0-9]+)$ ]] || return 1
    boot=${BASH_REMATCH[1]} target=${BASH_REMATCH[2]} pid_namespace=${BASH_REMATCH[3]}
    [[ $target != 1 ]] && mmga_require_gpu_boot "$boot"
}

same_container() {
    local current
    current=$(mmga_container_identity) && [[ $current == "$boot $target $pid_namespace" ]]
}

read_transport() {
    guest 8s <"$mmga_scripts/read-mmga-v2-desktop-transport.sh"
}

mmga_resolve_buffer() {
    requested_buffer=$buffer
    kwin_pid=
    if [[ $requested_buffer == default ]]; then
        transport=$(read_transport)
        read -r buffer kwin_pid <<<"$transport"
        [[ $buffer =~ ^(default|shm|dmabuf)$ && $kwin_pid =~ ^[1-9][0-9]*$ ]]
    fi
}
