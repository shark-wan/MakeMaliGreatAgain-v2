#!/usr/bin/env bash
# Capture synthetic Wayland touch latency without restarting the existing Plasma session.
set -Eeuo pipefail

if [[ $# != 8 ]]; then
    printf 'Usage: %s SERIAL EXPECTED_BOOT_ID CONTAINER XDG_RUNTIME_DIR ANDROID_HOSTPID_EXEC INPUT_ARTIFACTS TRACE_PROCESSOR NEW_OUTPUT_DIR\n' "${0##*/}" >&2
    exit 2
fi
serial=$1 boot=$2 container=$3 runtime=$4 hostpid=$5 artifacts=$6 processor=$7 out=$8
[[ -n $serial && $boot =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]]
[[ $container =~ ^[[:alnum:]][[:alnum:]_-]*$ && $runtime =~ ^/tmp/mmga-anland[.][[:alnum:]_-]+$ ]]
[[ $hostpid == "/data/local/tmp/${runtime##*/}/mmga-hostpid-exec" ]]
[[ -x $processor && -x $artifacts/touch-wayland && -s $artifacts/inject-tap.jar ]]
project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
source "$project/scripts/opd2407-fault-boot.sh"
mmga_require_gpu_boot "$boot"
(cd -- "$artifacts" && sha256sum -c SHA256SUMS)

mkdir -- "$out"
adb=(adb -s "$serial")
cli=/data/local/Droidspaces/bin/droidspaces
package=com.anland.consumer.mmga.depth
target= target_start= stage= guest_stage= trace_stage= client= trace_pid=
saved_refresh=0 idle_changed=0

device() {
    timeout -k 2s 8s "${adb[@]}" shell -n -T \
        "test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot' || exit 65
        $1"
}

same_container() {
    device "test \"\$($cli --name='$container' pid)\" = '$target' &&
        test \"\$(awk '{ sub(/^.*\\) /, \"\"); print \$20 }' '/proc/$target/stat')\" = '$target_start'"
}

process_start() {
    device "awk '{ sub(/^.*\\) /, \"\"); print \$20 }' '/proc/$1/stat'"
}

verify_pool_log() {
    awk '
        /Anland +: (reconnecting\.\.\.|buffer depth applied:|fallback triggered$)/ {
            applied = collected = connected = 0
        }
        /Anland +: buffer depth applied: min_undequeued=3 extra=1 total=4$/ { applied = 1 }
        /Anland +: collected 4 dma-bufs$/ { collected = applied }
        /Anland +: connected$/ { connected = collected }
        END { exit !connected }
    ' "$1"
}

snapshot_pool() {
    local phase=$1 code
    code=$(cat <<'ANDROID'
process_start() {
    awk '{ sub(/^.*\) /, ""); print $20 }' "/proc/$1/stat"
}

check_processes() {
    test "$(pidof "$package")" = "$consumer_pid" &&
        test "$(process_start "$consumer_pid")" = "$consumer_start" &&
        test "$(process_start "$kwin_pid")" = "$kwin_start"
}

snapshot_fds() {
    role=$1 pid=$2
    entries=$(ls -l "/proc/$pid/fd") || return 1
    fds=$(printf '%s\n' "$entries" | awk '
        sub(/ -> \/dmabuf:.*/, "") && $NF ~ /^[0-9]+$/ { print $NF }
    ') || return 1
    set --
    for fd in $fds; do set -- "$@" "/proc/$pid/fdinfo/$fd"; done
    test "$#" -gt 0 || return 1
    awk -v role="$role" '
        function emit() {
            if (file == "") return
            if (mount !~ /^[0-9]+$/ || inode !~ /^[0-9]+$/ ||
                size !~ /^[0-9]+$/ || exporter == "") {
                failed = 1
                return
            }
            count = split(file, parts, "/")
            printf "%s\t%s\t%s\t%s\t%s\t%s\n", role, parts[count], mount, inode, size, exporter
        }
        FNR == 1 { emit(); file = FILENAME; mount = inode = size = exporter = "" }
        $1 == "mnt_id:" { mount = $2 }
        $1 == "ino:" { inode = $2 }
        $1 == "size:" { size = $2 }
        $1 == "exp_name:" { exporter = $2 }
        END { emit(); if (failed) exit 1 }
    ' "$@"
}

check_processes && snapshot_fds consumer "$consumer_pid" &&
    snapshot_fds kwin "$kwin_pid" && check_processes
ANDROID
    )
    local fds=$out/pool-$phase-fds.tsv shared=$out/pool-$phase-shared.tsv
    if ! device "package='$package' consumer_pid='$consumer_pid' consumer_start='$consumer_start'
        kwin_pid='$kwin_pid' kwin_start='$kwin_start'
        $code" >"$fds"; then
        printf 'Cannot read stable consumer and KWin DMA-BUF descriptors (%s).\n' "$phase" >&2
        return 1
    fi
    LC_ALL=C comm -12 \
        <(awk -F '\t' '$1 == "consumer" {print $3 FS $4 FS $5 FS $6}' "$fds" | LC_ALL=C sort -u) \
        <(awk -F '\t' '$1 == "kwin" {print $3 FS $4 FS $5 FS $6}' "$fds" | LC_ALL=C sort -u) >"$shared"
    # Full-screen single-plane gralloc allocations include 1024 bytes of padding.
    if ! awk -F '\t' '$3 != 22401024 || $4 != "mtk_mm-uncached" {wrong = 1}
        END { exit wrong || NR != 4 }' "$shared"; then
        printf 'Expected four shared OPD2407 pixel DMA-BUFs (%s). See %s\n' "$phase" "$shared" >&2
        return 1
    fi
}

stop_client() {
    local status=0
    [[ -n $client ]] || return 0
    device "if test -s '$stage/runner.pid'; then
        read p < '$stage/runner.pid'; case \$p in ''|*[!0-9]*) exit 2;; esac
        if test \"\$p\" -gt 1 && test -d /proc/\$p &&
            test /proc/\$p/exe -ef '${hostpid%/*}/mmga-session-supervisor' &&
            tr '\\000' '\\n' < /proc/\$p/cmdline | grep -Fxq '$guest_stage/touch-wayland'; then
            kill -TERM \"\$p\"; fi; fi" || status=1
    wait "$client" || :
    client=
    grep -qxF 'mmga-session-supervisor: all descendants reaped' "$out/client.log" || status=1
    return "$status"
}

cleanup() {
    local status=$?
    trap - EXIT ERR
    trap '' HUP INT TERM
    stop_client || status=1
    if [[ -n $trace_pid ]]; then
        device "if test -d /proc/$trace_pid &&
            tr '\\000' '\\n' < /proc/$trace_pid/cmdline | grep -Fxq '$trace_stage/trace.pftrace'; then
            kill -TERM '$trace_pid'; fi" || status=1
    fi
    if [[ $idle_changed == 1 ]]; then
        device "dumpsys oplus_vrr_service oti '$touch_idle'" >"$out/oti-restore.txt" || status=1
    fi
    if [[ $saved_refresh == 1 ]]; then
        for key in min_refresh_rate peak_refresh_rate; do
            value=$(<"$out/$key.before")
            if [[ $value == null ]]; then
                device "settings --user '$android_user' delete system $key" || status=1
            else
                device "settings --user '$android_user' put system $key '$value'" || status=1
            fi
        done
        for key in min_refresh_rate peak_refresh_rate; do
            device "settings --user '$android_user' get system $key" >"$out/$key.after" || status=1
            cmp "$out/$key.before" "$out/$key.after" || status=1
        done
        device 'dumpsys oplus_vrr_service' >"$out/oti-restored.txt" || status=1
        [[ $(awk '$1 == "TouchIdle" && $2 == "switch:" {print $3}' "$out/oti-restored.txt") == "$touch_idle" ]] || status=1
    fi
    if [[ $guest_stage =~ ^/run/mmga-touch[.][[:alnum:]]{8}$ ]]; then
        same_container && device "rm -f -- '/proc/$target/root$guest_stage/touch-wayland' &&
            rmdir -- '/proc/$target/root$guest_stage'" || status=1
    fi
    if [[ $stage =~ ^/data/local/tmp/mmga-touch[.][[:alnum:]]{8}$ ]]; then
        device "rm -f -- '$stage/inject-tap.jar' '$stage/runner.pid' &&
            rmdir -- '$stage'" || status=1
    fi
    if [[ $trace_stage =~ ^/data/misc/perfetto-traces/mmga-touch[.][[:alnum:]]{8}$ ]]; then
        device "rm -f -- '$trace_stage/trace.pftrace' && rmdir -- '$trace_stage'" || status=1
    fi
    mmga_finish_gpu_guard || status=1
    printf '%s\n' "$status" >"$out/exit-code.txt"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'printf "Touch collection failed at line %s (exit %s). Evidence: %s\n" "$LINENO" "$?" "$out" >&2' ERR

[[ $(device 'id -u') == 0 && $(device getenforce) == Enforcing ]]
android_user=$(device 'am get-current-user')
[[ $android_user =~ ^[0-9]+$ ]]
apk=$(device "pm path --user '$android_user' '$package'" | sed -n 's/^package://p')
[[ $apk =~ ^/data/app/[^[:space:]\']+/base[.]apk$ ]]
device "sha256sum '$apk'" >"$out/installed-apk.sha256"
grep -q '^7097e05bbbd548eee583b2c14f94855ed202c82c089ee842f79c8770c20efe6d ' "$out/installed-apk.sha256"
consumer_pid=$(device "pidof '$package'")
[[ $consumer_pid =~ ^[1-9][0-9]+$ ]]
consumer_start=$(process_start "$consumer_pid")
[[ $consumer_start =~ ^[0-9]+$ ]]
consumer_log="logcat -d --pid='$consumer_pid' -v threadtime 'Anland:I' '*:S'"
device 'dumpsys window | grep mCurrentFocus' >"$out/focus-before.txt"
grep -Fq "$package/" "$out/focus-before.txt"
target=$(device "$cli --name='$container' pid")
[[ $target =~ ^[1-9][0-9]+$ ]]
target_start=$(process_start "$target")
[[ $target_start =~ ^[0-9]+$ ]]
guest=/proc/$target/root
device "test -S '$guest$runtime/wayland-0' && test -x '$hostpid' &&
    test -x '${hostpid%/*}/mmga-session-supervisor' && test ! -L '$guest/run' &&
    test \"\$(stat -c %u '$guest/run')\" = 0"
run_mode=$(device "stat -c %a '$guest/run'")
[[ $run_mode =~ ^[0-7]{3,4}$ ]]
(( (8#$run_mode & 0022) == 0 ))
uid=$(device "stat -c %u '$guest$runtime'")
gid=$(device "stat -c %g '$guest$runtime'")
[[ $uid =~ ^[1-9][0-9]*$ && $gid =~ ^[1-9][0-9]*$ ]]
[[ $(device "$cli --name='$container' run /usr/bin/id -u mmga") == "$uid" ]]
[[ $(device "$cli --name='$container' run /usr/bin/id -g mmga") == "$gid" ]]
groups=$(device "$cli --name='$container' run /usr/bin/id -G mmga")
[[ $groups =~ ^[0-9]+(\ [0-9]+)*$ ]]
if [[ $(device "stat -c %g '$guest/dev/dri/card0'") == 1000 && " $groups " != *' 1000 '* ]]; then
    groups+=' 1000'
fi
groups=${groups// /,}
printf 'boot=%s\ninit_pid=%s\ninit_start=%s\nconsumer_pid=%s\nconsumer_start=%s\nuid=%s\ngid=%s\ngroups=%s\nselinux=Enforcing\n' \
    "$boot" "$target" "$target_start" "$consumer_pid" "$consumer_start" "$uid" "$gid" "$groups" >"$out/identity.txt"

if device "$consumer_log" >"$out/consumer-before.log" && verify_pool_log "$out/consumer-before.log"; then
    pool_method=logcat
else
    pool_method=fdinfo
    kwin_pid=$(device "for p in \$(pidof kwin_wayland); do
        case \$p in ''|*[!0-9]*) exit 1;; esac
        if test /proc/\$p/exe -ef '$guest/usr/bin/kwin_wayland' &&
            tr '\\000' '\\n' < /proc/\$p/environ | grep -Fxq 'XDG_RUNTIME_DIR=$runtime'; then
            printf '%s\\n' \"\$p\"; fi
        done")
    if [[ ! $kwin_pid =~ ^[1-9][0-9]+$ ]]; then
        printf 'Could not identify one KWin process for %s.\n' "$runtime" >&2
        exit 1
    fi
    kwin_start=$(process_start "$kwin_pid")
    [[ $kwin_start =~ ^[0-9]+$ ]]
    printf 'kwin_pid=%s\nkwin_start=%s\n' "$kwin_pid" "$kwin_start" >>"$out/identity.txt"
    snapshot_pool before
    snapshot_pool confirm
    cmp "$out/pool-before-shared.tsv" "$out/pool-confirm-shared.tsv"
fi
printf 'pool_method=%s\n' "$pool_method" >>"$out/identity.txt"
device 'readlink /proc/1/ns/time; cat /proc/1/timens_offsets' >"$out/android-time-namespace.txt"
device "$hostpid --target-pid '$target' --uid '$uid' --gid '$gid' --groups '$groups' -- /bin/sh -ec '
    /usr/bin/readlink /proc/self/ns/time
    /usr/bin/cat /proc/self/timens_offsets
'" >"$out/probe-time-namespace.txt"
cmp "$out/android-time-namespace.txt" "$out/probe-time-namespace.txt"
awk 'NR > 1 && ($2 != 0 || $3 != 0) { exit 1 } END { if (NR != 3) exit 1 }' "$out/android-time-namespace.txt"

mmga_start_gpu_guard "$serial" "$boot" "$out"
for key in min_refresh_rate peak_refresh_rate; do
    value=$(device "settings --user '$android_user' get system $key")
    [[ $value =~ ^(null|Infinity|[0-9]+([.][0-9]+)?)$ ]]
    printf '%s\n' "$value" >"$out/$key.before"
done
device 'dumpsys oplus_vrr_service' >"$out/oti-before.txt"
touch_idle=$(awk '$1 == "TouchIdle" && $2 == "switch:" {print $3}' "$out/oti-before.txt")
[[ $touch_idle == true || $touch_idle == false ]]
saved_refresh=1
device "settings --user '$android_user' put system min_refresh_rate 60.0 &&
    settings --user '$android_user' put system peak_refresh_rate 60.0"
for key in min_refresh_rate peak_refresh_rate; do
    [[ $(device "settings --user '$android_user' get system $key") == 60.0 ]]
done
if [[ $touch_idle == true ]]; then
    idle_changed=1
    device 'dumpsys oplus_vrr_service oti false' >"$out/oti-apply.txt"
fi
device 'dumpsys oplus_vrr_service' >"$out/oti-active.txt"
[[ $(awk '$1 == "TouchIdle" && $2 == "switch:" {print $3}' "$out/oti-active.txt") == false ]]

save_mode() {
    device 'dumpsys display | grep mActiveSfDisplayMode' >"$out/mode-$1.txt"
    grep -Eq 'width=2000, height=2800, .*peakRefreshRate=60\.0, vsyncRate=60\.0,' "$out/mode-$1.txt"
}

for ((attempt=0; attempt<10; attempt++)); do
    mmga_check_gpu_guard
    save_mode before && break
    sleep .35
done
save_mode before

stage=$(device 'umask 077; mktemp -d /data/local/tmp/mmga-touch.XXXXXXXX')
[[ $stage =~ ^/data/local/tmp/mmga-touch[.][[:alnum:]]{8}$ ]]
trace_stage=$(device 'umask 077; mktemp -d /data/misc/perfetto-traces/mmga-touch.XXXXXXXX')
[[ $trace_stage =~ ^/data/misc/perfetto-traces/mmga-touch[.][[:alnum:]]{8}$ ]]
allocation=$(device "umask 077; mktemp -d '$guest/run/mmga-touch.XXXXXXXX'")
guest_stage=${allocation#"$guest"}
[[ $guest_stage =~ ^/run/mmga-touch[.][[:alnum:]]{8}$ ]]
same_container
timeout -k 2s 12s "${adb[@]}" push "$artifacts/touch-wayland" "$guest$guest_stage/touch-wayland" >"$out/push-client.log" 2>&1
timeout -k 2s 12s "${adb[@]}" push "$artifacts/inject-tap.jar" "$stage/inject-tap.jar" >"$out/push-injector.log" 2>&1
device "chmod 0755 '$guest$guest_stage' '$guest$guest_stage/touch-wayland' && chmod 0444 '$stage/inject-tap.jar'"
timeout -k 2s 53s "${adb[@]}" shell -n -T \
    "test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot' || exit 65
    printf '%s\\n' \"\$\$\" > '$stage/runner.pid' || exit
    exec '${hostpid%/*}/mmga-session-supervisor' '$hostpid' \
        --target-pid '$target' --uid '$uid' --gid '$gid' --groups '$groups' --chdir /home/mmga -- \
        /usr/bin/env -i PATH=/usr/bin:/bin LC_ALL=C.UTF-8 HOME=/home/mmga XDG_RUNTIME_DIR='$runtime' WAYLAND_DISPLAY=wayland-0 \
        LD_LIBRARY_PATH=/opt/mmga/wayland-1.26.0/lib /usr/bin/timeout -k 2s 46s '$guest_stage/touch-wayland'" \
    >"$out/client.log" 2>&1 &
client=$!
for ((attempt=0; attempt<30; attempt++)); do
    mmga_check_gpu_guard
    grep -qx ready "$out/client.log" && break
    kill -0 "$client"
    sleep .2
done
grep -qx ready "$out/client.log"

device 'dumpsys SurfaceFlinger --list' >"$out/layers.txt"
mapfile -t layers < <(sed -nE 's/^RequestedLayerState\{(([[:xdigit:]]+ )?SurfaceView\[com\.anland\.consumer\.mmga\.depth\/com\.anland\.consumer\.MainActivity\]\(BLAST\)#[0-9]+)([[:space:]].*|\})?$/\1/p' "$out/layers.txt")
[[ ${#layers[@]} == 1 ]]
layer=${layers[0]}
printf '%s\n' "$layer" >"$out/layer.txt"
sed -e 's/size_kb: 2048/size_kb: 8192/' -e 's/duration_ms: 11000/duration_ms: 29000/' \
    "$project/perf/display/surfaceflinger-frame.pbtxt" >"$out/trace-config.pbtxt"
timeout -k 2s 8s "${adb[@]}" shell -T \
    "test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot' || exit 65
    exec perfetto --background-wait --txt -c - -o '$trace_stage/trace.pftrace'" \
    <"$out/trace-config.pbtxt" >"$out/perfetto-pid.txt" 2>"$out/perfetto-start.log"
pid=$(<"$out/perfetto-pid.txt")
[[ $pid =~ ^[1-9][0-9]+$ ]]
trace_pid=$pid
for tap in {1..8}; do
    mmga_check_gpu_guard
    device "test \"\$(pidof '$package')\" = '$consumer_pid' &&
        test \"\$(awk '{ sub(/^.*\\) /, \"\"); print \$20 }' '/proc/$consumer_pid/stat')\" = '$consumer_start' &&
        dumpsys window | grep -F mCurrentFocus | grep -Fq '$package/' || exit 1
        CLASSPATH='$stage/inject-tap.jar' app_process /system/bin org.mmga.inputprobe.InjectTap 1400 1000" >>"$out/injected.tsv"
    sleep .35
    device "dumpsys SurfaceFlinger --latency '$layer'" >"$out/ring-$tap.txt"
done
save_mode after
stop_client
for ((attempt=0; attempt<160; attempt++)); do
    mmga_check_gpu_guard
    if device "test ! -d /proc/$trace_pid ||
        ! tr '\\000' '\\n' < /proc/$trace_pid/cmdline | grep -Fxq '$trace_stage/trace.pftrace'"; then
        trace_pid=
        break
    fi
    sleep .2
done
[[ -z $trace_pid ]]
timeout -k 2s 12s "${adb[@]}" pull "$trace_stage/trace.pftrace" "$out/trace.pftrace" >"$out/pull.log" 2>&1
[[ -s $out/trace.pftrace ]]
same_container
[[ $(device "pidof '$package'") == "$consumer_pid" && $(device getenforce) == Enforcing ]]
[[ $(process_start "$consumer_pid") == "$consumer_start" ]]
device 'dumpsys window | grep mCurrentFocus' >"$out/focus-after.txt"
grep -Fq "$package/" "$out/focus-after.txt"
if [[ $pool_method == fdinfo ]]; then
    snapshot_pool after
    cmp "$out/pool-before-shared.tsv" "$out/pool-after-shared.tsv"
else
    device "$consumer_log" >"$out/consumer-after.log"
    verify_pool_log "$out/consumer-after.log"
fi
python3 "$project/perf/display/input/summarize-touch.py" "$processor" anland "$out" --unique-ack \
    >"$out/matched.tsv" 2>"$out/match-summary.txt"
