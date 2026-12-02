#!/bin/sh
set -u
LC_ALL=C
TZ=Asia/Shanghai
export LC_ALL TZ
printf 'guest_snapshot_start='; date -Iseconds
ps -C ninja -o pid,ppid,etime,time,stat,args
pids=$(ps -C ninja -o pid=,args= | awk '/out\/Release/ && /chrome chrome_sandbox/ { print $1 }')
set -- $pids
fallback_log=$HOME/chromium-resume.uhCBrr7p/build.log
output=$HOME/chromium-cross/source/out/Release
log=$fallback_log
case $# in
    1)
        pid=$1
        active_log=$(readlink -e "/proc/$pid/fd/1")
        active_dir=$(readlink -e "/proc/$pid/cwd")
        if [ -n "$active_log" ] && [ -f "$active_log" ]; then log=$active_log; fi
        if [ -n "$active_dir" ] && [ -f "$active_dir/build.ninja" ]; then output=$active_dir; fi
        printf 'ninja_pid=%s\nprocess_cwd=%s\nprocess_stdout=%s\n' "$pid" "$active_dir" "$active_log"
        ;;
    *) printf 'matching_ninja_processes=%s\n' "$#" ;;
esac
printf 'build_log=%s\noutput_dir=%s\n' "$log" "$output"
if [ -f "$log" ]; then
    stat -c 'mtime=%y size=%s' -- "$log"
    awk '
        /^\[1\/[0-9]+\]/ {
            starts = NR
            first = $0
            errors = 0
            exit_marker = ""
        }
        /^\[[0-9]+\/[0-9]+\]/ {
            last = $0
            split($1, counts, /[^0-9]+/)
        }
        /^FAILED:|ninja: (error:|build stopped)|fatal error:|(^|[[:space:]])error:/ {
            if (starts > 0) errors++
        }
        /(^|[[:space:]])(exit_code|build_rc|build_status|build_exit|ninja_exit|exit_status)=/ {
            exit_marker = $0
        }
        END {
            printf "latest_invocation_first_progress_line=%d %s\n", starts, first
            printf "latest_invocation_last_progress=%s\n", last
            if (counts[3] > 0) printf "latest_invocation_percent=%.1f%%\n", 100*counts[2]/counts[3]
            printf "latest_invocation_error_matches=%d\n", errors
            printf "latest_invocation_exit_marker=%s\n", exit_marker == "" ? "absent" : exit_marker
        }
    ' "$log"
    tail -n 8 -- "$log"
fi
for product in chrome chrome_sandbox; do
    path=$output/$product
    if [ -e "$path" ]; then
        stat -c 'output_path=%n size=%s mode=%a mtime=%y' -- "$path"
        file -b -- "$path"
    else
        printf 'output_missing=%s\n' "$product"
    fi
done
if [ "$#" -eq 1 ]; then
    ps --ppid "$1" -o pid,ppid,etime,time,stat,comm
fi
df -h /
printf 'guest_snapshot_end='; date -Iseconds
