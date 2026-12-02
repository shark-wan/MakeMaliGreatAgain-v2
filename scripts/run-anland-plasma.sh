#!/usr/bin/env bash
# Start the packaged Plasma session after starting its container in Droidspaces.
set -euo pipefail

usage() {
    printf 'Usage: %s RUNNING_CONTAINER ANDROID_ARM64_ANLAND_DISPLAY_DAEMON\n' "${0##*/}" >&2
    printf 'Select the tablet with ANDROID_SERIAL. Override ANLAND_CONSUMER if needed.\n' >&2
    exit 2
}

[[ $# == 2 ]] || usage
container=$1
daemon=$2
activity=${ANLAND_CONSUMER:-com.anland.consumer.mali/com.anland.consumer.SecondaryActivity}
buffer_extra=${MMGA_ANLAND_BUFFER_EXTRA:-}
expected_boot=${MMGA_ANLAND_EXPECTED_BOOT_ID:-}
[[ $container =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]*$ && -f $daemon ]] || usage
[[ $activity =~ ^([a-zA-Z0-9_]+\.)+[a-zA-Z0-9_]+/\.?[a-zA-Z0-9_.]+$ ]] || usage
[[ -z $buffer_extra || $buffer_extra =~ ^[12]$ ]] || usage
[[ -z $expected_boot || $expected_boot =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] || usage

scripts=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
local_stage=$(mktemp -d)
remote_stage=
cleanup() {
    if [[ $remote_stage =~ ^/data/local/tmp/mmga-anland\.[a-zA-Z0-9]+$ ]]; then
        timeout 5s adb shell -T "rm -rf -- '$remote_stage'" >/dev/null 2>&1 || :
    fi
    rm -rf -- "$local_stage"
}
trap cleanup EXIT

for helper in mmga-hostpid-exec mmga-session-supervisor; do
    "${AARCH64_CC:-aarch64-linux-gnu-gcc}" -O2 -static -Wall -Wextra -Werror \
        "$scripts/$helper.c" -o "$local_stage/$helper"
done
cp -- "$daemon" "$local_stage/display-daemon"

cat >"$local_stage/session.sh" <<'ANDROID'
#!/system/bin/sh
set -eu
umask 077

stage=$1
container=$2
activity=$3
buffer_extra=$4
expected_boot=$5
base=/data/local/Droidspaces
cli=$base/bin/droidspaces
runtime=/tmp/${stage##*/}
socket=$stage/display.sock
desktop=
broker=
target=
target_start=
runtime_owned=0
lock_owned=0
consumer_lock_owned=0
consumer_started=0

die() {
    printf '%s\n' "$*" >&2
    exit 1
}

start_time() {
    awk '{ sub(/^.*\) /, ""); print $20 }' "/proc/$1/stat" 2>/dev/null
}

same_container() {
    [ -n "$target_start" ] && [ "$(start_time "$target")" = "$target_start" ]
}

display_ready() {
    [ -S "$guest$runtime/wayland-0" ] && grep -Fq 'fds delivered to producer' "$stage/broker.log"
}

own_child() {
    [ -n "$1" ] && [ "$(awk '$1 == "PPid:" { print $2 }' "/proc/$1/status" 2>/dev/null)" = "$$" ]
}

stop_child() {
    [ -n "$1" ] || return 0
    if own_child "$1"; then
        kill -TERM "$1" 2>/dev/null || :
        for delay in 1 2 3 4 5; do
            own_child "$1" || break
            sleep 1
        done
        if own_child "$1"; then kill -KILL "$1" 2>/dev/null || :; fi
    fi
    wait "$1" 2>/dev/null || :
}

cleanup() {
    trap '' INT TERM HUP
    stop_child "$desktop"
    stop_child "$broker"
    if [ "$consumer_started" = 1 ]; then
        am force-stop --user 0 "${activity%%/*}" >/dev/null 2>&1 || :
    fi
    if [ "$runtime_owned" = 1 ] && same_container; then
        "$cli" --name="$container" --user=mmga run /bin/rm -rf -- "$runtime" >/dev/null 2>&1 || :
    fi
    if [ "$lock_owned" = 1 ]; then rmdir -- "$lock" || :; fi
    if [ "$consumer_lock_owned" = 1 ]; then rmdir -- "$consumer_lock" || :; fi
    rm -rf -- "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

target=$("$cli" --name="$container" pid) || die "Start $container in Droidspaces first."
case "$target" in
    ''|*[!0-9]*|0|1) die "Start $container in Droidspaces first." ;;
esac
target_start=$(start_time "$target")
same_container || die "Container $container stopped during preflight."
guest=/proc/$target/root
[ -x "$guest/opt/mmga/bin/start-anland-plasma" ] || die 'The container is missing the MMGA Plasma launcher.'
[ -S "$guest/run/display.sock" ] || die 'Enable Anland Display in Droidspaces and restart this container.'
[ -c "$guest/dev/mali0" ] || die 'Enable GPU Access in Droidspaces and restart this container.'
[ -c "$guest/dev/dri/card0" ] || die 'The guest DRM device is missing. Check the MMGA device setup.'
desktop_uid=$("$cli" --name="$container" run /usr/bin/id -u mmga)
desktop_gid=$("$cli" --name="$container" run /usr/bin/id -g mmga)
desktop_groups=$("$cli" --name="$container" run /usr/bin/id -G mmga | tr ' ' ',')
case "$desktop_uid:$desktop_gid" in
    0:*|*:0|*[!0-9:]*|:*|*:) die 'Invalid desktop account.' ;;
esac
# Older test images expose the host card directly and need its owning group.
if [ "$(stat -c %g "$guest/dev/dri/card0")" = 1000 ]; then
    desktop_groups=$desktop_groups,1000
fi

# Scope the lock to this invocation of the container's init. A stale lock
# after a hard reset cannot prevent the next container start from launching.
boot_id=$(cat /proc/sys/kernel/random/boot_id)
[ -z "$expected_boot" ] || [ "$boot_id" = "$expected_boot" ] || die 'Android boot ID changed.'
consumer_lock=$base/.mmga-anland-${activity%%/*}.$boot_id.lock
mkdir -- "$consumer_lock" || die "Another session already uses ${activity%%/*}."
consumer_lock_owned=1
lock=$base/.mmga-anland-$container.$boot_id.$target.$target_start.lock
mkdir -- "$lock" || die "A Plasma session already owns $container, or the session lock failed."
lock_owned=1
"$cli" --name="$container" --user=mmga run /bin/mkdir -m 0700 -- "$runtime"
runtime_owned=1

# The built-in Droidspaces broker requires a nested-PID producer. The standalone
# legacy broker accepts the host-PID producer through a private socket bind.
setsid "$stage/display-daemon" "$socket" >"$stage/broker.log" 2>&1 </dev/null &
broker=$!
for delay in 1 2 3 4 5; do
    [ -S "$socket" ] && break
    own_child "$broker" || break
    sleep 1
done
if [ ! -S "$socket" ]; then
    cat "$stage/broker.log" >&2
    die 'Anland display daemon did not open its socket.'
fi
chmod 0711 "$stage"
chmod 0666 "$socket"

set --
if [ -n "$buffer_extra" ]; then set -- --ei mmga_buffer_extra "$buffer_extra"; fi
consumer_started=1
am start -S -W --user 0 -a android.intent.action.MAIN -f 0x18000000 -n "$activity" \
    --es socket_path "$socket" --es window_name "$container" "$@" || die "Cannot launch $activity."

same_container || die "Container $container stopped during display setup."
setsid "$stage/mmga-session-supervisor" "$stage/mmga-hostpid-exec" \
    --target-pid "$target" --container-net --anland-socket "$socket" \
    --uid "$desktop_uid" --gid "$desktop_gid" --groups "$desktop_groups" --chdir /home/mmga -- \
    /usr/bin/env -i LC_ALL=C.UTF-8 ANLAND_SOCKET=/run/display.sock MMGA_RUNTIME_DIR="$runtime" \
    /opt/mmga/bin/start-anland-plasma </dev/null &
desktop=$!

for delay in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    display_ready && break
    own_child "$desktop" && same_container || break
    sleep 1
done
if ! display_ready; then
    cat "$stage/broker.log" >&2
    die 'Plasma did not establish its Wayland socket and Anland buffer handoff.'
fi
printf 'target_pid=%s\nruntime_dir=%s\nhostpid=%s\nsession_pid=%s\n' \
    "$target" "$runtime" "$stage/mmga-hostpid-exec" "$$"
printf 'Plasma is running in %s. Press Ctrl-C to end this desktop session.\n' "$container"

while own_child "$desktop"; do
    same_container || die "Container $container stopped."
    own_child "$broker" || die 'Anland display daemon exited.'
    sleep 1
done
wait "$desktop"
ANDROID

[[ $(adb shell -T id -u) == 0 ]] || { echo 'This command requires an Android root ADB shell.' >&2; exit 1; }
remote_stage=$(adb shell -T 'umask 077; mktemp -d /data/local/tmp/mmga-anland.XXXXXX')
[[ $remote_stage =~ ^/data/local/tmp/mmga-anland\.[a-zA-Z0-9]+$ ]] || exit 1
adb push "$local_stage/"{display-daemon,mmga-hostpid-exec,mmga-session-supervisor,session.sh} "$remote_stage/" >/dev/null
adb shell -tt "chmod 0700 '$remote_stage/'* && exec /system/bin/sh '$remote_stage/session.sh' '$remote_stage' '$container' '$activity' '$buffer_extra' '$expected_boot'"
