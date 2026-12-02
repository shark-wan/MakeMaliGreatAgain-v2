#!/usr/bin/env bash
# Bounded concurrent GLES and Vulkan test of the pinned OPD2407 KDE candidate.
set -Eeuo pipefail

usage() {
    printf 'Usage: %s ADB_SERIAL EXPECTED_BOOT_ID DURATION_SECONDS ARM64_SUPERVISOR NEW_OUTPUT_DIR [CONTAINER_NAME]\n' "$0" >&2
    printf '   or: %s ADB_SERIAL EXPECTED_BOOT_ID DURATION_SECONDS ARM64_DISPLAY_DAEMON NEW_OUTPUT_DIR CONTAINER_NAME --imported\n' "$0" >&2
    printf '  [--consumer COMPONENT] [--apk-sha256 SHA256] [--buffer-extra 1|2] [--display-60hz] [--minimum-overlap SECONDS] [--forensics]\n' >&2
    exit 2
}
[[ $# -ge 5 ]] || usage
serial=$1
expected_boot=$2
duration=$3
session_binary=$4
out=$5
shift 5
candidate=mmga-kde-rgb32-20261128
named_candidate=0
if [[ $# -gt 0 && $1 != --* ]]; then
    candidate=$1
    named_candidate=1
    shift
fi
activity=
apk_sha256=
buffer_extra=
display_60hz=0
minimum_overlap=0
forensics=0
imported=0
while [[ $# -gt 0 ]]; do
    case $1 in
        --consumer) [[ $# -ge 2 ]] || usage; activity=$2; shift 2 ;;
        --apk-sha256) [[ $# -ge 2 ]] || usage; apk_sha256=$2; shift 2 ;;
        --buffer-extra) [[ $# -ge 2 ]] || usage; buffer_extra=$2; shift 2 ;;
        --display-60hz) display_60hz=1; shift ;;
        --minimum-overlap) [[ $# -ge 2 ]] || usage; minimum_overlap=$2; shift 2 ;;
        --forensics) forensics=1; shift ;;
        --imported) imported=1; shift ;;
        *) usage ;;
    esac
done
scripts=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$scripts/opd2407-fault-boot.sh"
default_activity=com.anland.consumer.mali/com.anland.consumer.MainActivity
if (( imported )); then
    (( named_candidate )) || usage
    default_activity=com.anland.consumer.mali/com.anland.consumer.SecondaryActivity
fi
activity=${activity:-$default_activity}
[[ -n $serial && $expected_boot =~ ^[[:xdigit:]-]{36}$ && $duration =~ ^[1-9][0-9]{1,2}$ ]] || usage
[[ $candidate =~ ^[[:alnum:]][[:alnum:]_-]*$ ]] || usage
[[ $activity =~ ^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+/[A-Za-z.][A-Za-z0-9_.]*$ ]] || usage
[[ -z $apk_sha256 || $apk_sha256 =~ ^[0-9a-f]{64}$ ]] || usage
[[ $activity == "$default_activity" || -n $apk_sha256 ]] || usage
[[ -z $buffer_extra || ( $buffer_extra =~ ^[12]$ && -n $apk_sha256 && $activity != "$default_activity" ) ]] || usage
[[ $minimum_overlap =~ ^(0|[1-9][0-9]{0,2})$ ]] || usage
(( duration >= 30 && duration <= 900 && minimum_overlap <= duration )) || usage
[[ -f $session_binary && -x $session_binary ]] || usage
mkdir -- "$out"

adb=(adb -s "$serial")
device() { timeout -k 2s 12s "${adb[@]}" shell -T "$@"; }
same_boot_device() {
    device "test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$expected_boot' || exit 65
        $1"
}
cli=/data/local/Droidspaces/bin/droidspaces
display=/data/local/tmp/$candidate/display
root=/data/local/Droidspaces/Containers/$candidate/rootfs
hostpid=/data/local/tmp/mmga-display-live-20261125-hostpid-exec
daemon=/data/local/tmp/mmga-display-live-20261125-display-daemon
package=${activity%/*}
launcher=com.android.launcher/com.android.launcher.Launcher
stage=
command_pid=
consumer_log_pid=
plasma_launcher_pid=
session_pid=
session_stage=
hostpid_options=
desktop_uid=62000
desktop_gid=62000
desktop_groups=786,1000
started=0
consumer=0
completed=0
settings_changed=0
touch_idle_changed=0
notification_granted=0
notification=android.permission.POST_NOTIFICATIONS

waitable() {
    local status=0
    # Preserve redirected stdin for the optional Android diagnostic snapshot.
    ( "$@" ) <&3 &
    command_pid=$!
    wait "$command_pid" || status=$?
    command_pid=
    return "$status"
} 3<&0

refresh_settings() {
    device settings --user 0 list system |
        awk -F= '$1 == "min_refresh_rate" || $1 == "peak_refresh_rate"' | LC_ALL=C sort
}

touch_idle_state() { awk '$1 == "TouchIdle" && $2 == "switch:" {print $3}' "$1"; }

notification_state() {
    device "dumpsys package '$package'" |
        awk -v permission="$notification:" '$1 == permission && $2 ~ /^granted=/ {print}'
}

capture_60hz() {
    local phase=$1
    waitable device dumpsys display >"$out/display-$phase.txt"
    rg -m 1 'mActiveSfDisplayMode=' "$out/display-$phase.txt" >"$out/mode-$phase.txt"
    grep -Eq 'width=2000, height=2800, .*peakRefreshRate=60\.0, vsyncRate=60\.0,' "$out/mode-$phase.txt"
}

restore_display_controls() {
    local status=0 key entry
    if (( notification_granted )); then
        same_boot_device "pm revoke --user 0 '$package' '$notification'" || status=1
        notification_state >"$out/notification-after.txt" || status=1
        cmp "$out/notification-before.txt" "$out/notification-after.txt" || status=1
    fi
    if (( touch_idle_changed )); then
        same_boot_device 'dumpsys oplus_vrr_service oti true' >"$out/oti-restore.txt" || status=1
        device dumpsys oplus_vrr_service >"$out/oplus-vrr-after.txt" || status=1
        [[ $(touch_idle_state "$out/oplus-vrr-after.txt") == true ]] || status=1
    fi
    if (( settings_changed )); then
        for key in min_refresh_rate peak_refresh_rate; do
            entry=$(awk -F= -v key="$key" '$1 == key {print}' "$out/refresh-before.txt")
            if [[ -n $entry ]]; then
                same_boot_device "settings --user 0 put system '$key' '${entry#*=}'" || status=1
            else
                same_boot_device "settings --user 0 delete system '$key'" || status=1
            fi
        done
        refresh_settings >"$out/refresh-after.txt" || status=1
        cmp "$out/refresh-before.txt" "$out/refresh-after.txt" || status=1
    fi
    return "$status"
}

stop_group() {
    local file=$1
    same_boot_device "if test -s '$file'; then read p <'$file'; case \$p in
        ''|*[!0-9]*) exit 2;; esac
        test \"\$p\" -gt 1 || exit 2
        if test -d /proc/\$p; then
            tr '\\000' '\\n' </proc/\$p/cmdline | grep -Fq '$stage/' || exit 3
            kill -TERM -- \"-\$p\" 2>/dev/null || true
        fi
    fi"
}

stop_plasma() {
    same_boot_device "if ! test -s '$stage/plasma.pid'; then exit 0; fi
        read p <'$stage/plasma.pid'
        case \$p in ''|*[!0-9]*) exit 2;; esac
        test \"\$p\" -gt 1 || exit 2
        if ! test -d /proc/\$p; then exit 0; fi
        test /proc/\$p/exe -ef '$stage/session-supervisor' || exit 3
        kill -TERM \"\$p\" || exit 4
        for i in 1 2 3 4 5 6; do
            if ! test -d /proc/\$p; then exit 0; fi
            sleep 1
        done
        exit 5"
}

read_imported_session() {
    local identity reported_target reported_pid reported_runtime reported_hostpid
    identity=$(tr -d '\r' <"$out/launcher.log")
    reported_target=$(sed -n 's/^target_pid=//p' <<<"$identity")
    reported_pid=$(sed -n 's/^session_pid=//p' <<<"$identity")
    reported_runtime=$(sed -n 's/^runtime_dir=//p' <<<"$identity")
    reported_hostpid=$(sed -n 's/^hostpid=//p' <<<"$identity")
    [[ $reported_target == "$target" && $reported_pid =~ ^[1-9][0-9]+$ ]] || return 1
    [[ $reported_hostpid =~ ^/data/local/tmp/mmga-anland\.[[:alnum:]_-]+/mmga-hostpid-exec$ ]] || return 1
    [[ $reported_runtime == "/tmp/$(basename -- "${reported_hostpid%/*}")" ]] || return 1
    session_pid=$reported_pid
    session_stage=${reported_hostpid%/*}
    runtime=$reported_runtime
    hostpid=$reported_hostpid
}

stop_imported_plasma() {
    local status=0 launcher_status=0
    [[ -n $plasma_launcher_pid ]] || return 0
    if [[ -z $session_pid ]]; then read_imported_session || :; fi
    if [[ -n $session_pid ]]; then
        same_boot_device "cat '$session_stage/broker.log'" >"$out/daemon.log" || status=1
        same_boot_device "test -d /proc/$session_pid || exit 0
            tr '\\000' '\\n' </proc/$session_pid/cmdline | grep -Fxq '$session_stage/session.sh' || exit 3
            kill -TERM $session_pid" || status=1
    else
        kill -TERM -- "-$plasma_launcher_pid" 2>/dev/null || :
    fi
    for _ in {1..30}; do
        kill -0 "$plasma_launcher_pid" 2>/dev/null || break
        sleep 0.5
    done
    if kill -0 "$plasma_launcher_pid" 2>/dev/null; then
        kill -TERM -- "-$plasma_launcher_pid" 2>/dev/null || :
        status=1
    else
        wait "$plasma_launcher_pid" || launcher_status=$?
        [[ $launcher_status == 0 || $launcher_status == 143 ]] || status=1
    fi
    tr -d '\r' <"$out/launcher.log" >"$out/plasma.log" || status=1
    if [[ -n $session_stage ]]; then
        same_boot_device "test ! -e '$session_stage' && test ! -e '$root$runtime'" || status=1
    fi
    return "$status"
}

cleanup() {
    local status=$?
    trap - EXIT ERR
    trap '' INT TERM
    set +e
    if [[ -n $command_pid ]]; then kill "$command_pid" 2>/dev/null; fi
    local end_boot
    end_boot=$(device 'cat /proc/sys/kernel/random/boot_id')
    if [[ $end_boot == "$expected_boot" && -n $stage ]]; then
        for service in gles vulkan; do
            stop_group "$stage/$service.pid" >>"$out/stop-services.txt" 2>&1 || status=1
        done
        if (( imported )); then
            stop_imported_plasma >>"$out/stop-services.txt" 2>&1 || status=1
        else
            stop_plasma >>"$out/stop-services.txt" 2>&1 || status=1
            stop_group "$stage/daemon.pid" >>"$out/stop-services.txt" 2>&1 || status=1
        fi
        if (( consumer )); then
            if (( imported )); then
                same_boot_device "if test \"\$(pidof '$package')\" = '$consumer_pid'; then
                    am force-stop --user 0 '$package' && input keyevent KEYCODE_HOME
                fi" >"$out/restore-foreground.txt" 2>&1 || status=1
            else
                same_boot_device "am force-stop --user 0 '$package' && input keyevent KEYCODE_HOME" >"$out/restore-foreground.txt" 2>&1 || status=1
            fi
        fi
        if (( started )); then
            same_boot_device "$cli --name=$candidate stop" >"$out/stop-container.txt" 2>&1 || status=1
        fi
    elif [[ $end_boot != "$expected_boot" ]]; then
        if [[ -n $plasma_launcher_pid ]]; then kill -TERM -- "-$plasma_launcher_pid" 2>/dev/null || :; fi
        status=1
    fi
    if [[ -n $consumer_log_pid ]]; then
        kill "$consumer_log_pid" 2>/dev/null
        wait "$consumer_log_pid" 2>/dev/null
    fi
    if [[ $end_boot == "$expected_boot" ]]; then
        restore_display_controls >>"$out/restore-display-controls.txt" 2>&1 || status=1
    fi
    mmga_finish_gpu_guard || status=1
    end_boot=$(device 'cat /proc/sys/kernel/random/boot_id')
    if [[ $end_boot == "$expected_boot" && -n $stage ]]; then
        if [[ -s $out/fault-first.txt ]]; then
            same_boot_device 'logcat -b all -d -v monotonic' >"$out/logcat-all.txt" 2>"$out/logcat-all.err" || status=1
        fi
        if [[ -n $buffer_extra && -n ${consumer_pid:-} && ! -s $out/consumer-logs.txt ]]; then
            device "logcat -d --pid=$consumer_pid -v monotonic 'Anland:V' '*:S'" \
                >"$out/consumer-cleanup-logs.txt" 2>"$out/consumer-cleanup-logs.err"
        fi
        local log_services=(gles vulkan)
        if (( ! imported )); then log_services+=(plasma daemon); fi
        for service in "${log_services[@]}"; do
            timeout -k 2s 45s "${adb[@]}" pull "$stage/$service.log" "$out/$service.log" >>"$out/pull-logs.txt" 2>&1 ||
                [[ $completed == 0 ]] || status=1
        done
        awk '$1 == "MMGA_CLIENT_UPTIME" { print $2, $3, $4 }' \
            "$out/gles.log" "$out/vulkan.log" >"$out/client-uptime.tsv" || [[ $completed == 0 ]] || status=1
        if [[ -n ${runtime:-} ]]; then
            device 'ps -A -o PID,NAME,ARGS' | awk -v runtime="$runtime/" -v stage="$stage/" 'index($0, runtime) || index($0, stage)' \
                >"$out/remaining-session-processes.txt" || status=1
            [[ ! -s $out/remaining-session-processes.txt ]] || status=1
        fi
        if (( imported )) && [[ $stage =~ ^/data/local/tmp/mmga-kde-soak\.[[:alnum:]_-]+$ ]]; then
            same_boot_device "rm -rf -- '$stage'" >>"$out/stop-services.txt" 2>&1 || status=1
        fi
    fi
    device "$cli show --json" >"$out/containers-after.json" || status=1
    device 'dumpsys window | grep mCurrentFocus' >"$out/foreground-after.txt" || status=1
    if (( started || imported )) && [[ -s "$out/containers-before.json" ]]; then
        jq -e --slurp 'map([.running[] | {name, pid}] | sort_by(.name)) | .[0] == .[1]' \
            "$out/containers-before.json" "$out/containers-after.json" >/dev/null || status=1
        rg -Fq "$launcher" "$out/foreground-after.txt" || status=1
    fi
    if (( completed && status == 0 )); then
        rg -qx 'mmga-session-supervisor: all descendants reaped' "$out/plasma.log" || status=1
        for service in gles vulkan; do
            awk -v duration="$duration" -f "$scripts/summarize-wayland-buffer-commits.awk" -f - \
                "$out/$service.log" >"$out/$service.commits" <<'AWK' || status=1
END { printf "first_commit_clock_s=%.6f\nlast_commit_clock_s=%.6f\n", first, last }
AWK
        done
        summarize_overlap || status=1
        summarize_fds || status=1
    fi
    if (( completed && status == 0 )); then
        printf 'RESULT=PASS\n'
    else
        status=1
        printf 'RESULT=FAIL\n'
    fi
    exit "$status"
}

read_device() {
    local attempt value
    for attempt in 1 2 3; do
        if value=$(timeout -k 1s 5s "${adb[@]}" shell -T "$@"); then
            printf '%s\n' "$value"
            return
        fi
        printf 'read-only ADB observation failed, attempt %d/3\n' "$attempt" >>"$out/observation-errors.txt"
        sleep 0.5
    done
    return 1
}

guest() {
    same_boot_device "$hostpid --target-pid $target $hostpid_options --uid $desktop_uid --gid $desktop_gid --groups $desktop_groups --chdir /home/mmga -- $*"
}

desktop_pids() {
    if (( ! imported )); then
        device 'pidof kwin_wayland && pidof plasmashell'
        return
    fi
    same_boot_device "for name in kwin_wayland plasmashell; do
        found=
        for p in \$(pidof \"\$name\"); do
            if tr '\\000' '\\n' 2>/dev/null </proc/\$p/environ | grep -Fxq 'XDG_RUNTIME_DIR=$runtime'; then
                test -z \"\$found\" || exit 2
                found=\$p
            fi
        done
        test -n \"\$found\" || exit 1
        printf '%s\\n' \"\$found\"
    done"
}

hash_consumer_apk() {
    local paths path count=0
    paths=$(device "pm path --user 0 '$package'") || return 1
    while IFS= read -r path; do
        [[ $path =~ ^package:(/[A-Za-z0-9._/+=~-]+\.apk)$ ]] || return 1
        path=${BASH_REMATCH[1]}
        device "sha256sum '$path'" || return 1
        if [[ $path == */base.apk || $paths == "package:$path" ]]; then
            (( count += 1 ))
        fi
    done <<< "$paths"
    [[ $count == 1 ]]
}

check_consumer_depth() {
    awk -v extra="$buffer_extra" '
        /buffer depth applied:/ {
            minimum = applied = total = ""
            for (i = 1; i <= NF; i++) {
                split($i, parts, "=")
                if (parts[1] == "min_undequeued") minimum = parts[2]
                if (parts[1] == "extra") applied = parts[2]
                if (parts[1] == "total") total = parts[2]
            }
            if (pending || minimum !~ /^[0-9]+$/ || applied != extra || total != minimum + extra) bad = 1
            pending = total
        }
        /collected [0-9]+ dma-bufs/ {
            for (i = 1; i < NF; i++) if ($i == "collected") {
                if (!pending || $(i + 1) != pending) bad = 1
                else { matched = 1; pending = 0 }
            }
        }
        /buffer depth unavailable|setBufferCount failed|queue_fail=[1-9][0-9]*/ { bad = 1 }
        END { exit !matched || pending || bad }
    ' "$out/consumer-logs.txt"
}

check_consumer_capture() {
    [[ -n $buffer_extra ]] || return 0
    if ! kill -0 "$consumer_log_pid" 2>/dev/null || [[ -s $out/consumer-logs.err ]]; then
        printf 'Anland consumer log stream failed.\n' >&2
        return 1
    fi
}

checkpoint_consumer_capture() {
    local phase=$1 snapshot mark
    snapshot=$out/consumer-$phase-logs.txt
    waitable same_boot_device "test \"\$(pidof '$package')\" = '$consumer_pid' &&
        logcat -d --pid=$consumer_pid -v monotonic 'Anland:V' '*:S'" >"$snapshot" || return 1
    mark=$(awk '/^[[:space:]]*[0-9]+\.[0-9]+[[:space:]]/ { last = $0 }
        END { if (!length(last)) exit 1; print last }' "$snapshot") || return 1
    # The current ring may have rotated. Use it to verify that the local stream caught up.
    for _ in {1..15}; do
        mmga_check_gpu_guard || return 1
        check_consumer_capture || return 1
        if grep -Fxq -- "$mark" "$out/consumer-logs.txt"; then
            check_consumer_depth
            return
        fi
        waitable sleep 0.2 || return 1
    done
    printf 'Anland consumer log stream missed the %s checkpoint.\n' "$phase" >&2
    return 1
}

summarize_overlap() {
    awk -v required="$minimum_overlap" '
        NF == 3 && $1 ~ /^(gles|vulkan)$/ && $2 ~ /^(start|end)$/ && $3 ~ /^[0-9]+[.][0-9]+$/ {
            key = $1 SUBSEP $2
            if (key in time) bad = 1
            time[key] = $3
            next
        }
        { bad = 1 }
        END {
            if (bad || NR != 4 || time["gles", "start"] == "" || time["vulkan", "start"] == "" ||
                time["gles", "end"] == "" || time["vulkan", "end"] == "") exit 1
            start = (time["gles", "start"] > time["vulkan", "start"]) ? time["gles", "start"] : time["vulkan", "start"]
            end = (time["gles", "end"] < time["vulkan", "end"]) ? time["gles", "end"] : time["vulkan", "end"]
            overlap = end - start
            if (overlap < 0) exit 1
            printf "concurrent_uptime_span_s=%.2f\n", overlap
            exit overlap + 0.0001 < required
        }
    ' "$out/client-uptime.tsv" >"$out/client-overlap.txt" || return 1
    awk -F= -v required="$minimum_overlap" '
        $1 == "first_commit_clock_s" { start[FILENAME] = $2 + 0 }
        $1 == "last_commit_clock_s" { end[FILENAME] = $2 + 0 }
        END {
            left = ARGV[1]; right = ARGV[2]
            if (!(left in start && left in end && right in start && right in end)) exit 1
            # WAYLAND_DEBUG shows time of day. Align logs that straddle midnight.
            delta = start[right] - start[left]
            adjustment = (delta < -43200) ? 86400 : ((delta > 43200) ? -86400 : 0)
            start[right] += adjustment
            end[right] += adjustment
            first = (start[left] > start[right]) ? start[left] : start[right]
            last = (end[left] < end[right]) ? end[left] : end[right]
            overlap = last - first
            if (overlap < 0) exit 1
            printf "concurrent_wayland_span_s=%.6f\n", overlap
            exit overlap + 0.0000001 < required
        }
    ' "$out/gles.commits" "$out/vulkan.commits" >>"$out/client-overlap.txt"
}

summarize_fds() {
    awk '
        NR == 1 { print "process before active_peak after before_sync active_peak_sync after_sync"; next }
        $1 == "before" { kwin_before = $3; plasma_before = $5; kwin_sync_before = $4; plasma_sync_before = $6 }
        $1 == "active" {
            if ($3 > kwin_peak) kwin_peak = $3
            if ($5 > plasma_peak) plasma_peak = $5
            if ($4 > kwin_sync_peak) kwin_sync_peak = $4
            if ($6 > plasma_sync_peak) plasma_sync_peak = $6
        }
        $1 == "after" { kwin_after = $3; plasma_after = $5; kwin_sync_after = $4; plasma_sync_after = $6 }
        END {
            if (!kwin_before || !plasma_before || !kwin_peak || !plasma_peak || !kwin_after || !plasma_after) exit 1
            printf "kwin %d %d %d %d %d %d\n", kwin_before, kwin_peak, kwin_after, kwin_sync_before, kwin_sync_peak, kwin_sync_after
            printf "plasmashell %d %d %d %d %d %d\n", plasma_before, plasma_peak, plasma_after, plasma_sync_before, plasma_sync_peak, plasma_sync_after
        }
    ' "$out/samples.txt" >"$out/fd-summary.txt"
}

boot_id=$(device 'cat /proc/sys/kernel/random/boot_id')
mmga_require_gpu_boot "$boot_id" || exit 1
[[ $boot_id == "$expected_boot" ]] || { printf 'Boot differs from EXPECTED_BOOT_ID.\n' >&2; exit 1; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'printf "soak: line %d failed (status %d): %s\n" "$LINENO" "$?" "$BASH_COMMAND" >&2' ERR
mmga_start_gpu_guard "$serial" "$expected_boot" "$out"
hash_consumer_apk >"$out/consumer-apk.sha256"
if [[ -n $apk_sha256 ]]; then
    awk -v expected="$apk_sha256" 'NR == 1 { first = $1 } NF == 2 && $2 ~ /\/base[.]apk$/ { base = $1 } END { exit (base ? base : (NR == 1 ? first : "")) != expected }' \
        "$out/consumer-apk.sha256"
fi
device "dumpsys package '$package' | grep -E 'version(Name|Code)='" >"$out/consumer-version.txt"
device "$cli show --json" >"$out/containers-before.json"
device 'dumpsys window | grep mCurrentFocus' >"$out/foreground-before.txt"
rg -Fq "$launcher" "$out/foreground-before.txt"
if (( imported )); then
    target=$(jq -er --arg candidate "$candidate" '[.running[] | select(.name == $candidate)] |
        if length == 1 then .[0].pid else error("Expected one running imported container") end' "$out/containers-before.json")
    [[ $target =~ ^[1-9][0-9]+$ ]]
    root=/proc/$target/root
    printf '%s\n' "$target" >"$out/container-pid.txt"
    same_boot_device "test \"\$($cli --name=$candidate pid)\" = '$target' &&
        test -S '$root/run/display.sock' && cat /proc/$target/mountinfo" >"$out/container-mounts.txt"
    same_boot_device "sha256sum '$root/opt/mmga/bin/start-anland-plasma' \
        '$root/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so' && getenforce" >"$out/identity.txt"
    sha256sum "$session_binary" >>"$out/identity.txt"
    same_boot_device "$cli --name=$candidate run -- /bin/sh -ec 'id -u mmga; id -g mmga; id -G mmga'" >"$out/desktop-account.txt"
    mapfile -t account <"$out/desktop-account.txt"
    [[ ${#account[@]} == 3 && ${account[0]} =~ ^[1-9][0-9]*$ && ${account[1]} =~ ^[1-9][0-9]*$ ]]
    [[ ${account[2]} =~ ^[1-9][0-9]*(\ [1-9][0-9]*)*$ && " ${account[2]} " == *' 786 '* ]]
    desktop_uid=${account[0]}
    desktop_gid=${account[1]}
    desktop_groups=${account[2]// /,}
    card_group=$(same_boot_device "stat -c %g '$root/dev/dri/card0'")
    if [[ $card_group == 1000 && ,$desktop_groups, != *,1000,* ]]; then desktop_groups+=,1000; fi
else
    jq -e --arg candidate "$candidate" '[.running[] | select(.name == $candidate)] | length == 0' "$out/containers-before.json" >/dev/null
    device "test -d '$display' && test -x '$hostpid' && test -x '$daemon' &&
        sha256sum '$root/opt/mmga/bin/start-anland-plasma' '$root/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so' '$hostpid' '$daemon' &&
        getenforce" >"$out/identity.txt"
    rg -Fq b084e9dcf41fe86427ca2a427ab14e2c328e562cc78b4b8eb0f75843da6350be "$out/identity.txt"
    rg -Fq ca11608d5cb6afae68e70a21f9b77c934c88342fa92958fa3693aa073fdf5450 "$out/identity.txt"
fi

mmga_check_gpu_guard
if (( display_60hz )); then
    refresh_settings >"$out/refresh-before.txt"
    awk -F= 'seen[$1]++ || ($2 !~ /^[0-9]+([.][0-9]+)?$/ && $2 != "Infinity") {exit 1}' "$out/refresh-before.txt"
    device dumpsys oplus_vrr_service >"$out/oplus-vrr-before.txt"
    original_oti=$(touch_idle_state "$out/oplus-vrr-before.txt")
    [[ $original_oti == true || $original_oti == false ]]
    settings_changed=1
    waitable same_boot_device 'settings --user 0 put system min_refresh_rate 60.0 && settings --user 0 put system peak_refresh_rate 60.0'
    refresh_settings >"$out/refresh-applied.txt"
    printf 'min_refresh_rate=60.0\npeak_refresh_rate=60.0\n' | cmp - "$out/refresh-applied.txt"
    if [[ $original_oti == true ]]; then
        touch_idle_changed=1
        waitable same_boot_device 'dumpsys oplus_vrr_service oti false' >"$out/oti-apply.txt"
    fi
    device dumpsys oplus_vrr_service >"$out/oplus-vrr-applied.txt"
    [[ $(touch_idle_state "$out/oplus-vrr-applied.txt") == false ]]
    waitable sleep 3.5
fi
if [[ -n $buffer_extra ]]; then
    notification_state >"$out/notification-before.txt"
    if grep -q 'granted=false' "$out/notification-before.txt"; then
        notification_granted=1
        waitable same_boot_device "pm grant --user 0 '$package' '$notification'"
    fi
    notification_state >"$out/notification-applied.txt"
    grep -q 'granted=true' "$out/notification-applied.txt"
fi
mmga_check_gpu_guard
if (( imported )); then
    stage=$(same_boot_device 'umask 077; mktemp -d /data/local/tmp/mmga-kde-soak.XXXXXX')
    [[ $stage =~ ^/data/local/tmp/mmga-kde-soak\.[[:alnum:]_-]{6}$ ]]
    socket=/run/display.sock
    setsid env ANDROID_SERIAL="$serial" ANLAND_CONSUMER="$activity" MMGA_ANLAND_BUFFER_EXTRA="$buffer_extra" \
        MMGA_ANLAND_EXPECTED_BOOT_ID="$expected_boot" "$scripts/run-anland-plasma.sh" "$candidate" "$session_binary" \
        </dev/null >"$out/launcher.log" 2>&1 &
    plasma_launcher_pid=$!
    for _ in {1..90}; do
        mmga_check_gpu_guard
        kill -0 "$plasma_launcher_pid" 2>/dev/null || break
        if read_imported_session; then break; fi
        waitable sleep 0.5
    done
    [[ -n $session_pid ]] || { printf 'Plasma launcher did not become ready. See %s/launcher.log\n' "$out" >&2; exit 1; }
    hostpid_options="--container-net --anland-socket '$session_stage/display.sock'"
    broker_log=$session_stage/broker.log
else
    stage=$(device "mktemp -d '$display/default.XXXXXX'")
    [[ $stage =~ ^$display/default\.[[:alnum:]]{6}$ ]]
    socket=/run/mmga-anland/${stage##*/}/display.sock
    runtime=/home/mmga/.local/run/${stage##*/}
    device "chmod 0755 '$stage'"
    timeout -k 2s 15s "${adb[@]}" push "$session_binary" "$stage/session-supervisor" >"$out/push-supervisor.txt" 2>&1
    device "chmod 0755 '$stage/session-supervisor'; sha256sum '$stage/session-supervisor'" >"$out/supervisor-sha256.txt"
    [[ $(cut -d ' ' -f 1 "$out/supervisor-sha256.txt") == "$(sha256sum "$session_binary" | cut -d ' ' -f 1)" ]]
    started=1
    waitable device "$cli --name=$candidate start" >"$out/start-container.txt" 2>&1
    waitable device "$cli --name=$candidate pid" >"$out/container-pid.txt"
    read -r target <"$out/container-pid.txt"
    [[ $target =~ ^[1-9][0-9]+$ ]]
    broker_log=$stage/daemon.log
    waitable device "nohup setsid '$daemon' '$stage/display.sock' >'$broker_log' 2>&1 </dev/null & echo \$! >'$stage/daemon.pid'"
    for _ in {1..20}; do
        mmga_check_gpu_guard
        if waitable device "test -S '$stage/display.sock'"; then break; fi
        waitable sleep 0.2
    done
    waitable device "test -S '$stage/display.sock' && chmod 0777 '$stage/display.sock'"
fi
waitable guest "/usr/bin/env -i PATH=/usr/bin:/bin /bin/sh -ec 'id; readlink /proc/self/ns/pid; test -w \"$socket\"; test -w /dev/dri/card0; test -w /dev/mali0; dpkg-query -W mmga-mesa-wayland mmga-clvk mmga-vaapi'" >"$out/session.txt"
if (( ! imported )); then
    depth_arg=
    if [[ -n $buffer_extra ]]; then depth_arg="--ei mmga_buffer_extra $buffer_extra"; fi
    consumer=1
    if [[ $activity != "$default_activity" ]]; then waitable device "am force-stop --user 0 '$package'"; fi
    waitable device "am start -W --user 0 -n '$activity' --es socket_path '$stage/display.sock' $depth_arg" >"$out/start-consumer.txt"
fi
for _ in {1..16}; do
    mmga_check_gpu_guard
    if waitable device "grep -q 'consumer connected' '$broker_log'"; then break; fi
    waitable sleep 0.25
done
waitable device "grep -q 'consumer connected' '$broker_log' && pidof '$package'" >"$out/consumer-pid.txt"
read -r consumer_pid <"$out/consumer-pid.txt"
[[ $consumer_pid =~ ^[1-9][0-9]+$ ]]
consumer=1
if [[ -n $buffer_extra ]]; then
    "${adb[@]}" shell -n -T "test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$expected_boot' || exit 65
        exec logcat --pid=$consumer_pid -v monotonic 'Anland:V' '*:S'" \
        >"$out/consumer-logs.txt" 2>"$out/consumer-logs.err" &
    consumer_log_pid=$!
fi
if (( ! imported )); then
    waitable device "nohup setsid '$stage/session-supervisor' '$hostpid' --target-pid '$target' --uid 62000 --gid 62000 --groups 786,1000 --chdir /home/mmga -- \
        /usr/bin/env -i LC_ALL=C.UTF-8 ANLAND_SOCKET='$socket' MMGA_RUNTIME_DIR='$runtime' \
        /opt/mmga/bin/start-anland-plasma >'$stage/plasma.log' 2>&1 </dev/null & echo \$! >'$stage/plasma.pid'"
fi
for _ in {1..24}; do
    mmga_check_gpu_guard
    if waitable desktop_pids >"$out/desktop-pids.txt"; then break; fi
    waitable sleep 0.5
done
mapfile -t desktop_pids <"$out/desktop-pids.txt"
[[ ${#desktop_pids[@]} == 2 && ${desktop_pids[0]} =~ ^[1-9][0-9]*$ && ${desktop_pids[1]} =~ ^[1-9][0-9]*$ ]]
kwin=${desktop_pids[0]}
plasma=${desktop_pids[1]}
for _ in {1..10}; do
    mmga_check_gpu_guard
    waitable sleep 0.5
done
for pid in "$kwin" "$plasma"; do
    waitable device "readlink /proc/$pid/ns/pid; tr '\\000' '\\n' </proc/$pid/environ | grep -E '^(ANLAND_SOCKET|PANVK_KBASE_[^=]*|MMGA_EGL_WAYLAND_KOPPER|LIBVA_[^=]*|TERMUX_VA_[^=]*|LD_PRELOAD)='; grep -E 'libvulkan_panfrost|libgallium|libtva_drm_shim_wayland|/mmga-vaapi/' /proc/$pid/maps" >"$out/process-$pid.txt"
    rg -Fxq "ANLAND_SOCKET=$socket" "$out/process-$pid.txt"
    if rg -q '^PANVK_KBASE_IMPORT_(CLEAR|SET)=' "$out/process-$pid.txt"; then exit 1; fi
done
waitable device 'dumpsys window | grep mCurrentFocus' >"$out/foreground-active.txt"
rg -Fq "$activity" "$out/foreground-active.txt"
if [[ -n $buffer_extra ]]; then checkpoint_consumer_capture start; fi
if (( display_60hz )); then capture_60hz before; fi

start_client() {
    local kind=$1 workload=$2
    waitable same_boot_device "nohup setsid /system/bin/sh -c '
        printf \"%s\\n\" \"\$\$\" > \"\$1\"
        result_file=\$2
        shift 2
        \"\$@\"
        printf \"%s\\n\" \"\$?\" > \"\$result_file\"
    ' mmga '$stage/$kind.pid' '$stage/$kind.status' \
        '$hostpid' --target-pid '$target' $hostpid_options --uid '$desktop_uid' --gid '$desktop_gid' --groups '$desktop_groups' --chdir /home/mmga -- \
        /usr/bin/env -i PATH=/usr/bin:/bin LC_ALL=C.UTF-8 HOME=/home/mmga XDG_RUNTIME_DIR='$runtime' WAYLAND_DISPLAY=wayland-0 \
        /bin/bash -ec 'set -a; source /etc/mmga/graphics.env; set +a; export WAYLAND_DEBUG=client GBM_BACKEND=dri
            read -r tick _ < /proc/uptime
            printf \"MMGA_CLIENT_UPTIME $kind start %s\\n\" \"\$tick\"
            status=0
            /usr/bin/timeout --foreground -k 2s ${duration}s $workload || status=\$?
            read -r tick _ < /proc/uptime
            printf \"MMGA_CLIENT_UPTIME $kind end %s\\n\" \"\$tick\"
            exit \"\$status\"' \
        >'$stage/$kind.log' 2>&1 </dev/null &"
}

sample() {
    local phase=$1 observation
    mmga_check_gpu_guard
    check_consumer_capture
    waitable read_device "read -r tick _ </proc/uptime || exit 2
        printf '%s %s ' '$phase' \"\$tick\"
        for p in $kwin $plasma; do
            test -d /proc/\$p/fd || exit 2
            links=\$(ls -l /proc/\$p/fd 2>/dev/null) || exit 2
            printf '%s\\n' \"\$links\" | awk '/ -> / {all++; if (/sync_file/) sync++} END {if (!all) exit 2; printf \"%d %d \", all, sync}' || exit 2
        done
        for name in gles vulkan; do
            if test -s '$stage'/\$name.status; then tr '\\n' ' ' <'$stage'/\$name.status; else printf '%s ' -; fi
            if test -e '$stage'/\$name.log; then printf '%d ' \"\$(wc -c <'$stage'/\$name.log)\"; else printf '0 '; fi
        done
        printf '\\n'" >"$out/sample-current.txt" || return 1
    read -r observation <"$out/sample-current.txt" || return 1
    observation=${observation% }
    [[ $observation =~ ^$phase\ [0-9]+\.[0-9]+\ [0-9]+\ [0-9]+\ [0-9]+\ [0-9]+\ (-|[0-9]+)\ [0-9]+\ (-|[0-9]+)\ [0-9]+$ ]] || return 1
    printf '%s\n' "$observation" >>"$out/samples.txt"
}

snapshot_forensics() {
    local output=$out/forensics-$1.txt
    if ! waitable timeout -k 1s 8s "${adb[@]}" shell -T sh -s "$stage" "$kwin" "$plasma" "$consumer_pid" >"$output" 2>&1 <<'ANDROID'
stage=$1
shift
surfaceflinger=$(pidof surfaceflinger) || exit 1
printf 'uptime '; cat /proc/uptime
for name in gles vulkan; do
    read -r pid < "$stage/$name.pid" || exit 1
    case "$pid" in ''|*[!0-9]*) exit 1 ;; esac
    set -- "$@" "$pid"
done
client_roots="$4 $5"
pid_tree=$(ps -A -o PID,PPID,NAME | awk -v roots="$client_roots" '
    BEGIN { n = split(roots, root); for (i = 1; i <= n; i++) wanted[root[i]] = 1 }
    NR > 1 { parent[$1] = $2 }
    END {
        do {
            added = 0
            for (pid in parent) if (wanted[parent[pid]] && !wanted[pid]) { wanted[pid] = 1; added = 1 }
        } while (added)
        for (pid in parent) if (wanted[pid]) print pid
    }
') || exit 1
for pid in "$1" "$2" "$3" $surfaceflinger $pid_tree; do
    case "$pid" in ''|*[!0-9]*) continue ;; esac
    printf '\n[process %s]\n' "$pid"
    for item in comm stat maps; do
        printf '[%s]\n' "$item"
        cat "/proc/$pid/$item"
    done
    ls -l "/proc/$pid/fd" | while IFS= read -r line; do
        case "$line" in
            *' -> '*dmabuf*|*' -> '*dma_buf*|*' -> '*sync_file*|*' -> /dev/mali'*|*' -> /dev/dri/'*) ;;
            *) continue ;;
        esac
        name=${line%% -> *}
        fd=${name##* }
        printf '[fd %s] %s\n' "$fd" "$line"
        fields=$(cat "/proc/$pid/fdinfo/$fd") || continue
        printf '%s\n' "$fields"
        ino=$(printf '%s\n' "$fields" | awk '$1 == "ino:" && $2 ~ /^[0-9]+$/ { print $2; exit }')
        if [ -n "$ino" ] && [ -d "/sys/kernel/dmabuf/buffers/$ino" ]; then
            for item in exporter_name size; do
                file=/sys/kernel/dmabuf/buffers/$ino/$item
                if [ -r "$file" ]; then printf '%s ' "$file"; cat "$file"; fi
            done
        fi
    done
    found=0
    for file in /sys/kernel/debug/*/ctx/"${pid}"_*/mem_allocs; do
        [ -r "$file" ] || continue
        found=1
        printf '[%s]\n' "$file"
        cat "$file"
    done
    if [ "$found" = 0 ]; then printf 'mem_allocs unavailable\n'; fi
    printf '[stat after snapshot]\n'
    cat "/proc/$pid/stat"
done
ANDROID
    then
        printf 'Forensic snapshot %s was incomplete; see %s.\n' "$1" "$output" >&2
    fi
}

printf 'candidate=%s\nboot=%s\nduration=%s\nminimum_overlap=%s\nremote_evidence=%s\nconsumer=%s\nbuffer_extra=%s\nforensics=%s\ndisplay_60hz=%s\n' \
    "$candidate" "$expected_boot" "$duration" "$minimum_overlap" "$stage" "$activity" "${buffer_extra:-default}" "$forensics" "$display_60hz" >"$out/run.txt"
if (( imported )); then
    printf 'launch_mode=imported\nlauncher_stage=%s\n' "$session_stage" >>"$out/run.txt"
fi
printf 'phase uptime_s kwin_fds kwin_sync_file plasma_fds plasma_sync_file gles_status gles_log_bytes vulkan_status vulkan_log_bytes\n' >"$out/samples.txt"
sample before
read -r _ start _ <"$out/sample-current.txt"
start=${start%.*}
start_client gles '/usr/bin/weston-simple-egl -o -v'
start_client vulkan '/usr/bin/vkcube --wsi wayland --width 480 --height 480 --suppress_popups'
elapsed=0
capture=0
early_snapshot=0
late_snapshot=0
while (( elapsed <= duration + 25 )); do
    sample active
    read -r _ now _ _ _ _ gles_status _ vk_status _ <"$out/sample-current.txt"
    elapsed=$(( ${now%.*} - start ))
    for status in "$gles_status" "$vk_status"; do
        [[ $status == - || $status == 124 ]]
    done
    if [[ $gles_status == 124 && $vk_status == 124 ]]; then break; fi
    if (( forensics && early_snapshot == 0 && elapsed >= 5 )); then
        snapshot_forensics early
        early_snapshot=1
    fi
    if (( forensics && late_snapshot == 0 && elapsed >= 140 )); then
        snapshot_forensics late
        late_snapshot=1
    fi
    if (( capture == 0 && elapsed >= duration / 2 )); then
        if (( display_60hz )); then capture_60hz midpoint; fi
        waitable timeout 8s "${adb[@]}" exec-out screencap -p >"$out/midpoint.png"
        capture=1
    fi
    waitable sleep 5
done
[[ $gles_status == 124 && $vk_status == 124 && $capture == 1 ]]
waitable sleep 2
sample after
waitable timeout 8s "${adb[@]}" exec-out screencap -p >"$out/desktop-end.png"
waitable device 'dumpsys window | grep mCurrentFocus' >"$out/foreground-end.txt"
rg -Fq "$activity" "$out/foreground-end.txt"
if (( display_60hz )); then capture_60hz end; fi
if [[ -n $buffer_extra ]]; then checkpoint_consumer_capture end; fi
waitable hash_consumer_apk >"$out/consumer-apk-after.sha256"
diff -u "$out/consumer-apk.sha256" "$out/consumer-apk-after.sha256" >"$out/consumer-apk.diff"
mmga_check_gpu_guard
completed=1
