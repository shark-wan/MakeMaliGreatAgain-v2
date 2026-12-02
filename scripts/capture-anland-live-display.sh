#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat <<'USAGE'
Capture a read-only Anland/KWin display snapshot from an Android device.

Usage:
  capture-anland-live-display.sh [ADB_SERIAL] [OUTPUT_DIRECTORY]

Defaults:
  ADB_SERIAL        ${ANDROID_SERIAL:-127.0.0.1:5555}
  OUTPUT_DIRECTORY  build/anland-live-capture-<UTC timestamp>

The script does not launch or stop apps, change the foreground Activity,
restart services, or modify Android configuration. Screenshots and logs stay
in the local output directory and are not added to Git automatically.
USAGE
}

if [[ ${1:-} == --help || ${1:-} == -h ]]; then
    usage
    exit 0
fi

serial=${1:-${ANDROID_SERIAL:-127.0.0.1:5555}}
timestamp=$(date -u +%Y%m%dT%H%M%SZ)
output_dir=${2:-"build/anland-live-capture-${timestamp}"}

if ! command -v adb >/dev/null 2>&1; then
    echo "adb is not installed or not in PATH" >&2
    exit 127
fi

if [[ -e "$output_dir" ]]; then
    echo "refusing to overwrite existing output directory: $output_dir" >&2
    exit 2
fi
mkdir -p "$output_dir"
adb_cmd=(adb -s "$serial")

if ! "${adb_cmd[@]}" get-state >/dev/null 2>&1; then
    if [[ "$serial" == *:* ]]; then
        echo "ADB target is not connected; attempting adb connect to $serial" >&2
        adb connect "$serial" >"$output_dir/adb-connect.txt" 2>&1 || true
    fi
fi

if ! "${adb_cmd[@]}" get-state >"$output_dir/adb-state.txt" 2>&1; then
    adb devices -l >"$output_dir/adb-devices.txt" 2>&1 || true
    cat >&2 <<EOF_ERROR
Cannot reach ADB target '$serial'. No device data was collected.
See $output_dir/adb-state.txt and $output_dir/adb-devices.txt.
EOF_ERROR
    exit 1
fi

capture_shell() {
    local name=$1
    shift
    if "${adb_cmd[@]}" shell "$@" >"$output_dir/$name" 2>&1; then
        printf 'captured %s\n' "$name"
    else
        local result=$?
        printf '\n[adb command exited %d]\n' "$result" >>"$output_dir/$name"
        printf 'partial %s (adb exit %d)\n' "$name" "$result" >&2
    fi
}

{
    printf 'serial=%s\n' "$serial"
    printf 'captured_at_utc=%s\n' "$(date -u --iso-8601=seconds)"
    printf 'host=%s\n' "$(hostname)"
    printf 'adb_state='; cat "$output_dir/adb-state.txt"
    printf '\n--- device identity ---\n'
    "${adb_cmd[@]}" shell getprop ro.product.device 2>&1 || true
    "${adb_cmd[@]}" shell getprop ro.build.version.release 2>&1 || true
    "${adb_cmd[@]}" shell date 2>&1 || true
} >"$output_dir/metadata.txt"

capture_shell processes.txt ps -A -o PID,PPID,NAME,ARGS
capture_shell droidspaces-containers.json \
    /data/local/Droidspaces/bin/droidspaces show --json
capture_shell activity.txt dumpsys activity activities
capture_shell window-displays.txt dumpsys window displays
capture_shell surfaceflinger-layers.txt dumpsys SurfaceFlinger --list
capture_shell surfaceflinger-state.txt dumpsys SurfaceFlinger
capture_shell filtered-logcat.txt logcat -d -v threadtime -s \
    'kwin_backend_anland:V' 'SurfaceFlinger:V' 'ActivityTaskManager:V' \
    'WindowManager:V' 'AndroidRuntime:V'

capture_device_log() {
    local device_path=$1
    local output_name=$2
    if "${adb_cmd[@]}" shell "if [ -r '$device_path' ]; then cat '$device_path'; else echo 'not readable: $device_path'; exit 1; fi" \
        >"$output_dir/$output_name" 2>&1; then
        printf 'captured %s\n' "$output_name"
    else
        printf 'not available: %s\n' "$device_path" >&2
    fi
}

capture_device_log \
    /data/local/tmp/mmga-kde-restored-20261127.log \
    kwin-live.log
capture_device_log \
    /data/local/tmp/mmga-display-live-20261125-di/daemon.log \
    anland-daemon.log

if "${adb_cmd[@]}" exec-out screencap -p >"$output_dir/screen.png" 2>"$output_dir/screencap.stderr"; then
    if [[ -s "$output_dir/screen.png" ]]; then
        sha256sum "$output_dir/screen.png" >"$output_dir/screen.sha256"
        printf 'captured screen.png\n'
    else
        rm -f "$output_dir/screen.png"
        echo 'screencap returned an empty image' >&2
    fi
else
    rm -f "$output_dir/screen.png"
    echo 'screencap failed; see screencap.stderr' >&2
fi

find "$output_dir" -maxdepth 1 -type f ! -name sha256sums.txt -print0 \
    | sort -z \
    | xargs -0r sha256sum >"$output_dir/sha256sums.txt"

printf 'read-only capture complete: %s\n' "$output_dir"
