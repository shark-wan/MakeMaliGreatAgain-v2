#!/usr/bin/env bash
# Compare two BufferQueue depths with the same probe APK and VA-API -6 rootfs.
set -Eeuo pipefail

if [[ $# != 3 || ${1:-} == --help ]]; then
    printf 'Usage: %s ADB_SERIAL EXPECTED_BOOT_ID NEW_OUTPUT_DIR\n' "$0"
    [[ ${1:-} == --help ]]
    exit
fi

serial=$1
expected_boot=$2
out=$(realpath -m -- "$3")
scripts=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
project=$(dirname -- "$scripts")
source "$scripts/opd2407-fault-boot.sh"

candidate=mmga-kde-va6-20261129
cli=/data/local/Droidspaces/bin/droidspaces
display=/data/local/tmp/$candidate/display
root=/data/local/Droidspaces/Containers/$candidate/rootfs
hostpid=/data/local/tmp/mmga-kde-clvk3-20261129/hostpid-exec
daemon=/data/local/tmp/mmga-display-live-20261125-display-daemon
package=com.anland.consumer.mmga.depth
activity=$package/com.anland.consumer.MainActivity
notification=android.permission.POST_NOTIFICATIONS
launcher=com.android.launcher/com.android.launcher.Launcher
boot_file=/proc/sys/kernel/random/boot_id
apk_path=${MMGA_DEPTH_APK:-"$project/$(cat "$project/build/anland-buffer-depth-dir")/output/anland-5.24-buffer-depth.apk"}
input_artifacts=${MMGA_INPUT_ARTIFACTS:-"$project/$(cat "$project/build/input-probe-dir")/artifacts"}
cube=${MMGA_DEPTH_VKCUBE:-"$HOME/.cache/mmga-display-vkcube/run-9/vkcube-debian-arm64"}
supervisor=${MMGA_DEPTH_SUPERVISOR:-"$project/build/kubuntu-kde-rootfs-va6/mmga-session-supervisor"}
archive=${MMGA_DEPTH_ROOTFS:-"$project/build/kubuntu-kde-rootfs-va6/repack/mmga-rootfs-debian13-arm64.tar.zst"}
processor=${MMGA_TRACE_PROCESSOR:-"$project/build/display-60hz.NjlYVz5d/perfetto-host/trace_processor"}
producer=${MMGA_PRODUCER_TRACE:-"$project/build/display-60hz.NjlYVz5d/producer-trace.9x2wrdIT/libmmga-anland-producer-trace.so"}
[[ -n $serial ]]
mmga_require_gpu_boot "$expected_boot"
adb=(adb -s "$serial")
active=0 device_job=
waitable() {
    local status=0
    "$@" <&3 &
    device_job=$!
    wait "$device_job" || status=$?
    device_job=
    return "$status"
} 3<&0
device() {
    if (( active )); then
        waitable timeout -k 2s 10s "${adb[@]}" shell -T "$@"
    else
        timeout -k 2s 10s "${adb[@]}" shell -T "$@"
    fi
}

mkdir -- "$out"
exec > >(tee "$out/runner.log") 2>&1
{
    git -C "$project" rev-parse HEAD
    git -C "$project" diff --exit-code HEAD -- scripts perf/display
    git -C "$project" ls-files --error-unmatch -- scripts/run-opd2407-anland-depth-ab.sh perf/display/summarize-depth-ab.py
    sha256sum "${BASH_SOURCE[0]}" "$scripts/opd2407-fault-boot.sh"
} >"$out/source.txt"

verify() {
    local wanted=$1 file=$2 actual
    actual=$(sha256sum -- "$file")
    printf '%s\n' "$actual" >>"$out/artifacts.sha256"
    [[ ${actual%% *} == "$wanted" ]]
}

verify d294aa3e225f87b6d6b1de5d02fb8925c7f924806b6b63c6c1f6819d815d9ac0 "$apk_path"
verify 82d51166c92ece18c11f565a88c06ab36c7c2534c45feac5ff2c2c5e68195060 "$archive"
verify 5286aba864c00b889b9695ae156421cfd2dece8d4296813291b4d2bf3fbcbd3e "$cube"
verify 2915ff78648fc9cf6ccd1ca49496645b4af0cf90151d229ddccd5e17eb4fe43c "$input_artifacts/touch-wayland"
verify 2d8270aa9df0e844a1359f02525678a719eb63a80239a602c020320b217f7899 "$input_artifacts/inject-tap.jar"
verify c9b5fa97ed4145eca816d05b5e7ec237ccf8fdce918f31820fc8a529be379f7e "$supervisor"
verify 1c70af0054faa5b6e3010a4d9c3f3d58ba546188be4ddfa8020127b901237f17 "$producer"
verify f4acbe5388d8e5d9f3aac9c509026902a1cf6e50ad0b888bdba9acc12b83d886 "$processor"
"$processor" --version >"$out/trace-processor-version.txt"
cp "$project/perf/display/surfaceflinger-frame.pbtxt" "$out/continuous.pbtxt"
sed 's/duration_ms: 11000/duration_ms: 17000/' "$out/continuous.pbtxt" >"$out/touch.pbtxt"

stage= guestdir= trial= target= runtime=
client_job= trace_path= trace_pid= trace_dir= probe_pid=
installed=0 started=0 settings_changed=0 oti_changed=0
notification_granted=0
boot_unchanged() { [[ $(device cat "$boot_file") == "$expected_boot" ]]; }
focused() { device 'dumpsys window | grep mCurrentFocus'; }
refresh_settings() {
    device settings --user 0 list system |
        awk -F= '$1 == "min_refresh_rate" || $1 == "peak_refresh_rate"' | LC_ALL=C sort
}
touch_idle_state() { awk '$1 == "TouchIdle" && $2 == "switch:" {print $3}' "$1"; }
notification_state() {
    device dumpsys package "$package" |
        awk -v permission="$notification:" '$1 == permission && $2 ~ /^granted=/ {print; exit}'
}

kill_owned() {
    local role=$1 executable=$2 option=$3
    device "if test -s '$stage/$role.pid'; then
        read p < '$stage/$role.pid'; case \$p in ''|*[!0-9]*) exit 2;; esac
        test \$p -gt 1 || exit 2
        test -d /proc/\$p || exit 0
        if test -n '$executable'; then
            test /proc/\$p/exe -ef '$executable' || exit 3
        else
            tr '\\000' '\\n' < /proc/\$p/cmdline | grep -Fq '$stage/' || exit 3
        fi
        kill -TERM -- \"${option}\$p\" || exit 4
        for i in 1 2 3 4 5 6; do
            test -d /proc/\$p || exit 0
            test \"\$(awk '/^State:/ {print \$2}' /proc/\$p/status 2>/dev/null)\" = Z && exit 0
            sleep 1
        done
        exit 5
    fi"
}

clean_arm() {
    [[ -n $stage ]] || return 0
    local status=0 log
    boot_unchanged || return 1
    if [[ -n $client_job ]]; then
        kill_owned client '' - || status=1
        kill "$client_job" 2>/dev/null || :
        wait "$client_job" 2>/dev/null || :
        client_job=
    fi
    kill_owned plasma "$stage/session-supervisor" '' || status=1
    if [[ -n $probe_pid ]]; then
        device "logcat -d --pid='$probe_pid' -v monotonic 'Anland:V' '*:S'" >"$trial/consumer.log" || status=1
    fi
    device am force-stop --user 0 "$package" || status=1
    kill_owned daemon "$daemon" - || status=1
    if (( started )); then
        device "$cli --name=$candidate stop" >"$trial/container-stop.txt" || status=1
    fi
    for log in daemon plasma; do
        if device "test -f '$stage/$log.log'"; then
            device cat "$stage/$log.log" >"$trial/$log.log" || status=1
        fi
    done
    device ps -A -o PID,NAME,ARGS |
        awk -v run="$runtime/" -v dir="$stage/" 'index($0, run) || index($0, dir)' >"$trial/remaining-processes.txt" || status=1
    [[ ! -s $trial/remaining-processes.txt ]] || status=1
    if (( status == 0 )); then
        device "rm -rf -- '$root$guestdir' '$stage' '$root$runtime'" || return 1
        stage= guestdir= probe_pid= started=0
    fi
    return "$status"
}

cleanup() {
    local status=$? key entry same_boot=0
    trap - EXIT ERR
    trap '' INT TERM
    set +e
    active=0
    if [[ -n $device_job ]]; then
        kill "$device_job" 2>/dev/null
        wait "$device_job" 2>/dev/null
    fi
    if boot_unchanged; then
        same_boot=1
        clean_arm >>"$out/cleanup.log" 2>&1 || status=1
    else
        status=1
    fi
    if [[ -n $trace_dir ]] && (( same_boot )); then
        if [[ -n $trace_path && -z $trace_pid ]]; then
            local pid_file
            pid_file=$trial/${trace_path##*-}
            pid_file=${pid_file%.pftrace}/perfetto-pid.txt
            [[ ! -s $pid_file ]] || trace_pid=$(<"$pid_file")
            [[ $trace_pid =~ ^[1-9][0-9]+$ ]] || trace_pid=
        fi
        if [[ -n $trace_pid ]]; then
            device "if test -r /proc/$trace_pid/cmdline &&
                tr '\\000' '\\n' < /proc/$trace_pid/cmdline | grep -Fxq '$trace_path'; then
                kill -TERM '$trace_pid'
            fi" || status=1
        fi
        if [[ -n $trace_path ]]; then
            timeout -k 2s 10s "${adb[@]}" pull "$trace_path" "$trial/aborted.pftrace" || :
        fi
        if [[ -z $trace_path || -s $trial/aborted.pftrace ]]; then
            device "rm -rf -- '$trace_dir'" || status=1
        else
            printf '%s\n' "$trace_path" >"$out/remote-trace-retained.txt"
        fi
    fi
    if (( installed && same_boot )); then
        device am force-stop --user 0 "$package" || status=1
        device pm uninstall --user 0 "$package" >"$out/uninstall.txt" || status=1
        [[ -z $(device "pm path --user 0 '$package' || :") ]] || status=1
    elif (( same_boot && notification_granted )); then
        device pm revoke --user 0 "$package" "$notification" || status=1
        notification_state >"$out/notification-after.txt" || status=1
        cmp "$out/notification-before.txt" "$out/notification-after.txt" || status=1
    fi
    if (( oti_changed && same_boot )); then
        device dumpsys oplus_vrr_service oti "$original_oti" >"$out/oti-restore.txt" || status=1
        device dumpsys oplus_vrr_service >"$out/oplus-vrr-after.txt" || status=1
        [[ $(touch_idle_state "$out/oplus-vrr-after.txt") == "$original_oti" ]] || status=1
    fi
    if (( settings_changed && same_boot )); then
        for key in min_refresh_rate peak_refresh_rate; do
            entry=$(awk -F= -v key="$key" '$1 == key {print; exit}' "$out/refresh-before.txt")
            if [[ -n $entry ]]; then
                device settings --user 0 put system "$key" "${entry#*=}" || status=1
            else
                device settings --user 0 delete system "$key" || status=1
            fi
        done
        refresh_settings >"$out/refresh-after.txt" || status=1
        cmp "$out/refresh-before.txt" "$out/refresh-after.txt" || status=1
        device input keyevent KEYCODE_HOME || status=1
        focused >"$out/foreground-after.txt" || status=1
        grep -Fq "$launcher" "$out/foreground-after.txt" || status=1
        packages >"$out/packages-after.txt" || status=1
        cmp "$out/packages-before.txt" "$out/packages-after.txt" || status=1
    fi
    if [[ -s $out/containers-before.json ]]; then
        device "$cli show --json" >"$out/containers-after.json" || status=1
        jq -e --slurp 'map([.running[] | {name, pid}] | sort_by(.name)) | .[0] == .[1]' \
            "$out/containers-before.json" "$out/containers-after.json" >/dev/null || status=1
    fi
    mmga_finish_gpu_guard || status=1
    printf 'exit=%s\n' "$status" >"$out/result.txt"
    exit "$status"
}

packages() {
    local name
    for name in com.anland.consumer com.anland.consumer.mali; do
        device pm path --user 0 "$name"
        device "dumpsys package '$name' | grep -E '^[[:space:]]+(versionCode|versionName)='"
    done
}

push() {
    timeout -k 2s 15s "${adb[@]}" push "$1" "$2"
    local local_hash remote_hash
    local_hash=$(sha256sum -- "$1")
    remote_hash=$(device "sha256sum '$2'")
    printf '%s\n' "$remote_hash"
    [[ ${local_hash%% *} == "${remote_hash%% *}" ]]
}

wait_for() {
    local attempts=$1
    shift
    local attempt
    for (( attempt = 0; attempt < attempts; attempt++ )); do
        mmga_check_gpu_guard || return
        if "$@"; then return 0; fi
        waitable sleep .2
    done
    return 1
}

capture_mode() {
    local name=$1 directory=$2
    device dumpsys display >"$directory/display-$name.txt"
    rg -m 1 'mActiveSfDisplayMode=' "$directory/display-$name.txt" >"$directory/mode-$name.txt"
    grep -Eq 'width=2000, height=2800, .*peakRefreshRate=60\.0, vsyncRate=60\.0,' "$directory/mode-$name.txt"
}

start_arm() {
    local extra=$1 kwin
    stage=$(device "mktemp -d '$display/depth.XXXXXX'")
    [[ $stage =~ ^$display/depth\.[[:alnum:]]{6}$ ]] || { stage=; return 1; }
    runtime=/home/mmga/.local/run/${stage##*/}
    socket=/run/mmga-anland/${stage##*/}/display.sock
    guestdir=/var/tmp/mmga-${stage##*/}
    device "chmod 0755 '$stage'; mkdir -m 0755 '$root$guestdir'"
    push "$supervisor" "$stage/session-supervisor" >>"$trial/staged.txt"
    push "$producer" "$root$guestdir/producer.so" >>"$trial/staged.txt"
    push "$cube" "$root$guestdir/vkcube" >>"$trial/staged.txt"
    push "$input_artifacts/touch-wayland" "$root$guestdir/touch-wayland" >>"$trial/staged.txt"
    cat >"$trial/kwin-launcher" <<EOF
#!/bin/sh
export LD_PRELOAD='$guestdir/producer.so'
export MMGA_ANLAND_PRODUCER_TRACE='$guestdir/report/producer.tsv'
exec '$guestdir/kwin_wayland' "\$@"
EOF
    cat >"$trial/launch-session" <<EOF
#!/bin/sh
set -eu
/usr/bin/mount --bind '$guestdir/kwin-launcher' /usr/bin/kwin_wayland
/usr/bin/cmp '$guestdir/kwin-launcher' /usr/bin/kwin_wayland
exec /usr/bin/setpriv --reuid 62000 --regid 62000 --groups 786,1000 \\
    /usr/bin/env -i LC_ALL=C.UTF-8 ANLAND_SOCKET='$socket' MMGA_RUNTIME_DIR='$runtime' \\
    /opt/mmga/bin/start-anland-plasma
EOF
    push "$trial/kwin-launcher" "$root$guestdir/kwin-launcher" >>"$trial/staged.txt"
    push "$trial/launch-session" "$root$guestdir/launch-session" >>"$trial/staged.txt"
    device "mkdir -m 0700 '$root$guestdir/report' && chown 62000:62000 '$root$guestdir/report' &&
        cp -p '$root/usr/bin/kwin_wayland' '$root$guestdir/kwin_wayland' &&
        cmp '$root/usr/bin/kwin_wayland' '$root$guestdir/kwin_wayland' &&
        chmod 0755 '$stage/session-supervisor' '$root$guestdir/kwin-launcher' '$root$guestdir/launch-session' \
            '$root$guestdir/vkcube' '$root$guestdir/touch-wayland'"
    started=1
    device "$cli --name=$candidate start" >"$trial/container-start.txt"
    target=$(device "$cli --name=$candidate pid")
    [[ $target =~ ^[1-9][0-9]+$ ]]
    device "$hostpid --target-pid '$target' --uid 62000 --gid 62000 --groups 786,1000 -- /usr/bin/dpkg-query -W mmga-clvk mmga-mesa-wayland mmga-vaapi" >"$trial/rootfs-packages.txt"
    printf 'mmga-clvk\t3.0+gitd73cb4bd452f-3\nmmga-mesa-wayland\t26.3.0-devel+wayland1.26.0-1\nmmga-vaapi\t27.0.0~devel+git07cd3a1-6\n' |
        cmp - "$trial/rootfs-packages.txt"
    active=1
    device "nohup setsid '$daemon' '$stage/display.sock' >'$stage/daemon.log' 2>&1 </dev/null & echo \$! >'$stage/daemon.pid'"
    wait_for 25 device "test -S '$stage/display.sock'"
    device "chmod 0777 '$stage/display.sock'"
    device am force-stop --user 0 "$package"
    device "am start -W --user 0 -n '$activity' --es socket_path '$stage/display.sock' --ei mmga_buffer_extra '$extra'" >"$trial/activity-start.txt"
    wait_for 40 device "grep -q 'consumer connected' '$stage/daemon.log'"
    device pidof "$package" >"$trial/probe-pid.txt"
    probe_pid=$(<"$trial/probe-pid.txt")
    [[ $probe_pid =~ ^[1-9][0-9]+$ ]]
    if [[ -f $out/probe-pids.txt ]] && grep -qxF "$probe_pid" "$out/probe-pids.txt"; then
        return 1
    fi
    printf '%s\n' "$probe_pid" >>"$out/probe-pids.txt"
    device "nohup setsid '$stage/session-supervisor' '$hostpid' --target-pid '$target' --uid 0 --gid 0 --chdir /home/mmga -- \
        '$guestdir/launch-session' >'$stage/plasma.log' 2>&1 </dev/null & echo \$! >'$stage/plasma.pid'"
    wait_for 45 device "test -S '$root$runtime/wayland-0' && pidof plasmashell >/dev/null"
    device pidof kwin_wayland >"$trial/kwin-pid.txt"
    kwin=$(<"$trial/kwin-pid.txt")
    [[ $kwin =~ ^[1-9][0-9]+$ ]]
    device "grep -F '$guestdir/producer.so' /proc/$kwin/maps &&
        grep -E '^(Uid|Gid|Groups|CapEff|NoNewPrivs):' /proc/$kwin/status &&
        readlink /proc/$kwin/ns/mnt /proc/$target/ns/mnt" >"$trial/kwin-identity.txt"
    rg -Fq "$guestdir/producer.so" "$trial/kwin-identity.txt"
    rg -q '^Uid:\s+62000\s+62000\s+62000\s+62000$' "$trial/kwin-identity.txt"
    rg -q '^Gid:\s+62000\s+62000\s+62000\s+62000$' "$trial/kwin-identity.txt"
    rg -q '^Groups:\s+786\s+1000\s*$' "$trial/kwin-identity.txt"
    [[ $(tail -n2 "$trial/kwin-identity.txt" | sort -u | wc -l) == 2 ]]
    rg -q '^CapEff:\s+0+$' "$trial/kwin-identity.txt"
    rg -q '^NoNewPrivs:\s+1$' "$trial/kwin-identity.txt"
    device "readlink /proc/1/ns/time; cat /proc/1/timens_offsets;
        readlink /proc/$kwin/ns/time; cat /proc/$kwin/timens_offsets" >"$trial/kwin-time-namespace.txt"
    cmp <(sed -n '1,3p' "$trial/kwin-time-namespace.txt") <(sed -n '4,6p' "$trial/kwin-time-namespace.txt")
    awk 'NR % 3 != 1 && ($2 != 0 || $3 != 0) {exit 1} END {if (NR != 6) exit 1}' "$trial/kwin-time-namespace.txt"
    focused >"$trial/foreground.txt"
    grep -Fq "$activity" "$trial/foreground.txt"
    device dumpsys oplus_vrr_service >"$trial/oplus-vrr.txt"
    [[ $(touch_idle_state "$trial/oplus-vrr.txt") == false ]]
}

start_client() {
    local log=$1 command=$2
    local environment="/usr/bin/env -i PATH=/usr/bin:/bin LC_ALL=C.UTF-8 HOME=/home/mmga XDG_RUNTIME_DIR='$runtime' WAYLAND_DISPLAY=wayland-0"
    "${adb[@]}" shell -T "exec setsid /system/bin/sh -c '
        printf \"%s\\n\" \"\$\$\" > \"\$1\"; shift; \"\$@\"; exit \$?
    ' mmga '$stage/client.pid' '$hostpid' --target-pid '$target' --uid 62000 --gid 62000 --groups 786,1000 --chdir /home/mmga -- \
        $environment $command" >"$log" 2>&1 &
    client_job=$!
}

capture_layer() {
    local regex
    regex='^(RequestedLayerState\{)?([[:xdigit:]]+ )?SurfaceView\[com\.anland\.consumer\.mmga\.depth/com\.anland\.consumer\.MainActivity\]\(BLAST\)#[0-9]+'
    device dumpsys SurfaceFlinger --list >"$trial/layers.txt"
    mapfile -t layers < <(rg -o "$regex" "$trial/layers.txt" | sed 's/^RequestedLayerState{//')
    [[ ${#layers[@]} == 1 ]] || return 1
    layer=${layers[0]}
}

start_trace() {
    local type=$1
    trace_path="$trace_dir/${trial##*/}-$type.pftrace"
    waitable timeout -k 2s 12s "${adb[@]}" shell -T \
        "perfetto --background-wait --txt -c - -o '$trace_path'" \
        <"$out/$type.pbtxt" >"$trial/$type/perfetto-pid.txt" 2>"$trial/$type/perfetto-start.txt"
    trace_pid=$(<"$trial/$type/perfetto-pid.txt")
    [[ $trace_pid =~ ^[1-9][0-9]+$ ]] || { trace_pid=; return 1; }
}

finish_trace() {
    local type=$1
    wait_for 95 device "test ! -r /proc/$trace_pid/cmdline ||
        ! tr '\\000' '\\n' < /proc/$trace_pid/cmdline | grep -Fxq '$trace_path'"
    waitable timeout -k 2s 10s "${adb[@]}" pull "$trace_path" "$trial/$type/trace.pftrace" >"$trial/$type/pull.txt"
    [[ -s $trial/$type/trace.pftrace ]]
    trace_pid= trace_path=
}

collect_continuous() {
    local dir=$trial/continuous
    capture_mode before "$dir"
    start_trace continuous
    start_client "$dir/client.log" "/bin/bash -ec 'set -a; source /etc/mmga/graphics.env; set +a; export GBM_BACKEND=dri;
        exec /usr/bin/timeout --foreground -k 2s 18s \"\$1\" --wsi wayland --fullscreen --present_mode 2 --rgba8 --min-images 5 --c 600' mmga '$guestdir/vkcube'"
    wait_for 18 grep -qF 'MMGA swapchain extent=2800x2000 mode=2 format=37 colorspace=0 images=5' "$dir/client.log"
    grep -qF 'Selected GPU 0: Mali-G615 MC6' "$dir/client.log"
    waitable sleep 3.5
    mmga_check_gpu_guard
    device "dumpsys SurfaceFlinger --latency '$layer'" >"$dir/layer-latency.txt"
    capture_mode after "$dir"
    wait "$client_job"
    client_job=
    device rm -- "$stage/client.pid"
    finish_trace continuous
    waitable python3 "$scripts/summarize-surfaceflinger-latency.py" --min-frames 100 "$dir/layer-latency.txt" >"$dir/pacing.tsv"
    awk -F '\t' 'NR == 2 {good = $2 >= 16650000 && $2 <= 16690000 &&
        $10 >= 15800000 && $10 <= 17500000 && $8 >= 100} END {exit !good}' "$dir/pacing.tsv"
    waitable python3 "$project/perf/display/summarize-frame-trace.py" "$processor" "$dir/trace.pftrace" "$layer" \
        "$dir/layer-latency.txt" >"$dir/matched.tsv" 2>"$dir/frame-summary.txt"
    if ! waitable python3 "$project/perf/display/summarize-frame-backlog.py" "$processor" "$dir/trace.pftrace" "$layer" \
        "$dir/layer-latency.txt" >"$dir/backlog.tsv" 2>"$dir/backlog-summary.txt"; then
        printf 'PARTIAL: backlog reconstruction failed; see backlog-summary.txt\n' >"$dir/backlog-status.txt"
    fi
}

collect_touch() {
    local dir=$trial/touch tap
    start_client "$dir/client.log" "/usr/bin/timeout --foreground -k 2s 35s '$guestdir/touch-wayland'"
    wait_for 30 grep -qx ready "$dir/client.log"
    printf '%s\n' "$layer" >"$dir/layer.txt"
    capture_mode before "$dir"
    device dumpsys input >"$dir/input-state.txt"
    start_trace touch
    for tap in {1..8}; do
        mmga_check_gpu_guard
        device "CLASSPATH='$injector' app_process /system/bin org.mmga.inputprobe.InjectTap 1400 1000" >>"$dir/injected.tsv"
        waitable sleep .35
        device "dumpsys SurfaceFlinger --latency '$layer'" >"$dir/ring-$tap.txt"
    done
    capture_mode after "$dir"
    finish_trace touch
    device cat "$root$guestdir/report/producer.tsv" >"$dir/producer.tsv"
    waitable python3 "$project/perf/display/input/summarize-touch.py" \
        "$processor" anland "$dir" --allow-prior-producer-loss >"$dir/matched.tsv"
    awk -F '\t' 'NR > 1 && $2 != "touch" {bad=1} END {exit bad || NR != 9}' "$dir/matched.tsv"
    kill_owned client '' -
    wait "$client_job" || :
    client_job=
    device rm -- "$stage/client.pid"
}

collect_depth() {
    local extra=$1 label=$2 min_undequeued
    trial=$out/$label
    mkdir -- "$trial" "$trial/continuous" "$trial/touch"
    printf '%s\n' "$extra" >"$trial/extra.txt"
    mmga_check_gpu_guard
    device cat "$boot_file" >"$trial/boot-before.txt"
    device "settings --user 0 get system screen_brightness; settings --user 0 get system accelerometer_rotation;
        settings get global low_power; dumpsys battery | grep temperature" >"$trial/controls.txt"
    start_arm "$extra"
    wait_for 18 capture_layer
    if [[ -f $out/layers.txt ]] && grep -qxF "$layer" "$out/layers.txt"; then
        return 1
    fi
    printf '%s\n' "$layer" | tee -a "$out/layers.txt" >"$trial/layer.txt"
    collect_continuous
    collect_touch
    device cat "$boot_file" >"$trial/boot-after.txt"
    grep -qxF "$expected_boot" "$trial/boot-after.txt"
    clean_arm >"$trial/teardown.txt" 2>&1
    active=0
    grep -qxF 'mmga-session-supervisor: all descendants reaped' "$trial/plasma.log"
    grep -Fq 'fds delivered to producer' "$trial/daemon.log"
    python3 - "$trial/consumer.log" "$extra" >"$trial/verified-depth.txt" <<'PY'
import pathlib
import re
import sys

log = pathlib.Path(sys.argv[1]).read_text()
extra = int(sys.argv[2])
applied = re.findall(r"buffer depth applied: min_undequeued=(\d+) extra=(\d+) total=(\d+)", log)
collected = re.findall(r"collected (\d+) dma-bufs", log)
if len(applied) != 1 or len(collected) != 1:
    sys.exit("Expected a single successful BufferQueue initialization and DMA-BUF collection")
minimum, configured, total = map(int, applied[0])
if configured != extra or total != minimum + extra or int(collected[0]) != total:
    sys.exit("BufferQueue depth and collected DMA-BUF count did not match the requested arm")
if re.search(r"queue_fail=[1-9]|setBufferCount failed|buffer depth unavailable|fall(?:ing)? back.*\bSHM\b",
             log, flags=re.IGNORECASE):
    sys.exit("Consumer reported a failed queue or fallback")
if "queue_fail=0" not in log:
    sys.exit("Missing consumer pacing counter")
if not re.search(r"connecting to .*\(2800x2000, \d+ bufs, root=[01] format=1 HDR=0\)", log):
    sys.exit("Missing 2800x2000 SDR RGBA8888 consumer configuration")
print(minimum)
PY
    min_undequeued=$(<"$trial/verified-depth.txt")
    printf '%s\t%s\t%s\n' "$label" "$extra" "$min_undequeued" >>"$out/valid-arms.tsv"
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'printf "A/B runner line %d (status %d): %s\n" "$LINENO" "$?" "$BASH_COMMAND" >&2' ERR
mmga_start_gpu_guard "$serial" "$expected_boot" "$out"
[[ $(device am get-current-user) == 0 ]]
device "$cli show --json" >"$out/containers-before.json"
jq -e '.running | length == 1 and .[0].name == "Debian"' "$out/containers-before.json" >/dev/null
focused >"$out/foreground-before.txt"
grep -Fq "$launcher" "$out/foreground-before.txt"
packages >"$out/packages-before.txt"
device "pm path --user 0 '$package' || :" >"$out/probe-path-before.txt"
device "test -d '$display' && test -x '$hostpid' && test -x '$daemon' &&
    sha256sum '$root/usr/bin/kwin_wayland' '$root/opt/mmga/bin/start-anland-plasma' \
        '$root/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so' '$hostpid' '$daemon'
    getenforce" >"$out/import-identity.txt"
grep -q '^1696c40dbcf1291c8622e0686b4e7988274b534a37d50a062c53a4aacaa8ffdb ' "$out/import-identity.txt"
grep -q '^b084e9dcf41fe86427ca2a427ab14e2c328e562cc78b4b8eb0f75843da6350be ' "$out/import-identity.txt"
grep -q '^ca11608d5cb6afae68e70a21f9b77c934c88342fa92958fa3693aa073fdf5450 ' "$out/import-identity.txt"
grep -qxF Permissive "$out/import-identity.txt"
device sha256sum /system/framework/oplus-services.jar /system/lib64/libvulkan.so >"$out/platform.sha256"
grep -qxF '354e2ab8c1b0721ace6c71c7166fbd9d2088ffc066bd077b4455949b53892bf5  /system/framework/oplus-services.jar' "$out/platform.sha256"
grep -qxF '8b6b03c7b9395f87e27a040bc5c23a96e2dc78151a51406e4cd5003d554c7d64  /system/lib64/libvulkan.so' "$out/platform.sha256"
device getprop ro.build.fingerprint >"$out/fingerprint.txt"
device perfetto --query >"$out/perfetto-query.txt"
awk '$1 == "android.surfaceflinger.frame" {found=1} END {exit !found}' "$out/perfetto-query.txt"
refresh_settings >"$out/refresh-before.txt"
awk -F= '$2 !~ /^[0-9]+([.][0-9]+)?$/ && $2 != "Infinity" {exit 1}' "$out/refresh-before.txt"
device dumpsys oplus_vrr_service >"$out/oplus-vrr-before.txt"
original_oti=$(touch_idle_state "$out/oplus-vrr-before.txt")
[[ $original_oti == true || $original_oti == false ]]
settings_changed=1
device settings --user 0 put system min_refresh_rate 60.0
device settings --user 0 put system peak_refresh_rate 60.0
refresh_settings >"$out/refresh-applied.txt"
printf 'min_refresh_rate=60.0\npeak_refresh_rate=60.0\n' | cmp - "$out/refresh-applied.txt"
if [[ $original_oti == true ]]; then
    oti_changed=1
    device dumpsys oplus_vrr_service oti false >"$out/oti-apply.txt"
fi
device dumpsys oplus_vrr_service >"$out/oplus-vrr-applied.txt"
[[ $(touch_idle_state "$out/oplus-vrr-applied.txt") == false ]]
sleep 3.5
mmga_check_gpu_guard
trace_dir=$(device "mktemp -d /data/misc/perfetto-traces/mmga-depth.XXXXXX")
[[ $trace_dir =~ ^/data/misc/perfetto-traces/mmga-depth\.[[:alnum:]]{6}$ ]] || { trace_dir=; exit 1; }
injector=$trace_dir/inject-tap.jar
push "$input_artifacts/inject-tap.jar" "$injector" >"$out/staged-injector.txt"
device chmod 0444 "$injector"
if [[ -s $out/probe-path-before.txt ]]; then
    printf 'Preinstalled probe; verify and preserve.\n' >"$out/install.txt"
else
    installed=1
    timeout -k 2s 30s "${adb[@]}" install --user 0 "$apk_path" >"$out/install.txt"
    grep -qxF Success "$out/install.txt"
fi
remote_apk_path=$(device pm path --user 0 "$package")
remote_apk_path=${remote_apk_path#package:}
[[ $remote_apk_path =~ ^/data/app/[-_/a-zA-Z0-9.=~]+/base\.apk$ ]]
device "sha256sum '$remote_apk_path'" >"$out/installed-apk.sha256"
grep -q '^d294aa3e225f87b6d6b1de5d02fb8925c7f924806b6b63c6c1f6819d815d9ac0 ' "$out/installed-apk.sha256"
# Grant only the probe's notification permission for the measurement to prevent
# its onResume permission request from repeatedly covering the display.
notification_state >"$out/notification-before.txt"
notification_before=$(<"$out/notification-before.txt")
if [[ $notification_before == *'granted=false'* ]]; then
    notification_granted=1
    device pm grant --user 0 "$package" "$notification"
fi
notification_state >"$out/notification-applied.txt"
grep -q 'granted=true' "$out/notification-applied.txt"

collect_depth 2 warmup-plus2
collect_depth 1 warmup-plus1
collect_depth 2 pair1-plus2
collect_depth 1 pair1-plus1
collect_depth 1 pair2-plus1
collect_depth 2 pair2-plus2
collect_depth 2 pair3-plus2
collect_depth 1 pair3-plus1
[[ $(cut -f3 "$out/valid-arms.tsv" | sort -u | wc -l) == 1 ]]
mmga_check_gpu_guard
python3 "$project/perf/display/summarize-depth-ab.py" "$out" >"$out/percentiles.tsv"
