#!/usr/bin/env bash
# Compare PRIME2 queue depth on the isolated OPD2407 KDE candidate.
set -Eeuo pipefail

if [[ $# != 4 ]]; then
    printf 'usage: %s ADB_SERIAL EXPECTED_BOOT_ID INPUT_DIRECTORY NEW_RESULT_DIRECTORY\n' "$0" >&2
    exit 2
fi
serial=$1
expected_boot=$2
inputs=$(cd "$3" && pwd)
out=$4
[[ -n $serial && $expected_boot =~ ^[[:xdigit:]-]{36}$ ]]
for input in avc.mp4 software.nv12 probe-prime2-decode trace-va-submit.so \
             termux-va libgallium_drv_video.so libtva_drm_shim_wayland.so; do
    test -s "$inputs/$input"
done
test "$(stat -c %s "$inputs/software.nv12")" -eq $((640 * 360 * 3 / 2 * 300))
mkdir -- "$out"

adb=(adb -s "$serial")
candidate=mmga-kde-clvk3-20261129
cli=/data/local/Droidspaces/bin/droidspaces
prefix=/data/local/tmp/$candidate
hostpid=$prefix/hostpid-exec
launcher=com.android.launcher/com.android.launcher.Launcher
faults='GPU Fault 0x|CS_FATAL|CS_BUS_FAULT|GPU_SHAREABILITY_FAULT|fatal.*CSF|CSF.*(bus fault|fault|timeout)|KCPU.*(timeout|timed out)|FENCE_(SIGNAL|WAIT).*(timeout|timed out)|kernel BUG|Internal error|Kernel panic'
monitor=
client=
stage=
started=0
target=

device() { timeout -k 2s 12s "${adb[@]}" shell -T "$@"; }

read_device() {
    local result
    for _ in 1 2 3; do
        if result=$(timeout -k 1s 5s "${adb[@]}" shell -T "$@"); then
            printf '%s\n' "$result"
            return 0
        fi
        sleep .25
    done
    return 1
}

stop_codec() {
    device "test -s '$stage/codec.pid' || exit 0
        read p < '$stage/codec.pid'
        case \$p in ''|*[!0-9]*) exit 2;; esac
        test \"\$p\" -gt 1 || exit 2
        owned() {
            test /proc/\$p/exe -ef '$stage/termux-va' &&
            tr '\\000' '\\n' </proc/\$p/cmdline | grep -Fxq '$codec_ipc'
        }
        if owned; then
            kill -TERM \"\$p\" || exit 3
            for i in 1 2 3 4 5 6 7 8 9 10; do
                if ! owned; then break; fi
                sleep .1
            done
            if owned; then kill -KILL \"\$p\" || exit 4; fi
        elif test /proc/\$p/exe -ef '$stage/termux-va'; then
            exit 5
        fi
        for i in 1 2 3 4 5; do
            if ! owned; then
                if test -S '$codec_ipc/termux-va.sock'; then rm '$codec_ipc/termux-va.sock' || exit 6; fi
                if test -f '$codec_ipc/termux-va.sock.lock' && ! test -L '$codec_ipc/termux-va.sock.lock'; then
                    rm '$codec_ipc/termux-va.sock.lock' || exit 6
                fi
                rm '$stage/codec.pid' || exit 6
                printf 'codec pid %s stopped; checked executable and socket path\\n' \"\$p\"
                exit 0
            fi
            sleep .1
        done
        exit 7"
}

cleanup() {
    local status=$?
    trap - EXIT ERR
    set +e
    if [[ -n $client ]]; then
        kill -TERM "$client" 2>/dev/null
        wait "$client" 2>/dev/null
    fi
    local boot
    boot=$(device 'cat /proc/sys/kernel/random/boot_id')
    printf '%s\n' "$boot" >"$out/boot-after.txt"
    if [[ $boot == "$expected_boot" ]]; then
        if [[ -n ${codec_ipc:-} ]]; then
            stop_codec >>"$out/stop-codec.txt" 2>&1 || status=1
        fi
        if [[ -n ${app_out:-} ]]; then
            device "if test -d '$app_out'; then
                rm -f '$app_out/avc.mp4' '$app_out/probe-prime2-decode' '$app_out/trace-va-submit.so' \
                    '$app_out/libgallium_drv_video.so' '$app_out/libtva_drm_shim_wayland.so' \
                    '$app_out/termuxva_drv_video.so' '$app_out/verify-1.nv12' '$app_out/verify-2.nv12'
                rmdir '$codec_ipc' '$app_out' || exit 1
            fi" >"$out/stop-guest-files.txt" 2>&1 || status=1
        fi
        if (( started )); then
            device "$cli --name=$candidate stop" >"$out/stop-container.txt" 2>&1 || status=1
        fi
        if [[ -n $stage ]]; then
            device "ps -A -o PID,NAME,ARGS | grep -F '$stage/' | grep -v '[g]rep -F'" \
                >"$out/remaining-session-processes.txt"
            [[ ! -s $out/remaining-session-processes.txt ]] || status=1
        fi
    else
        status=1
    fi
    if [[ -n $monitor ]]; then
        kill "$monitor" 2>/dev/null
        wait "$monitor" 2>/dev/null
    fi
    device dmesg >"$out/dmesg-after.log" && [[ -s $out/dmesg-after.log ]] || status=1
    rg -i "$faults" "$out/dmesg-after.log" >"$out/faults-after.txt"
    [[ $? == 1 ]] || status=1
    device "$cli show --json" >"$out/containers-after.json" || status=1
    device 'dumpsys window | grep mCurrentFocus' >"$out/foreground-after.txt" || status=1
    if [[ -s $out/containers-before.json ]]; then
        jq -es 'map([.running[] | {name, pid}] | sort_by(.name)) | .[0] == .[1]' \
            "$out/containers-before.json" "$out/containers-after.json" >/dev/null || status=1
    fi
    rg -Fq "$launcher" "$out/foreground-after.txt" || status=1
    printf 'exit=%d\n' "$status"
    exit "$status"
}

check() {
    local status=0
    kill -0 "$monitor" 2>/dev/null || return 1
    rg -iq "$faults" "$out/dmesg-live.log" || status=$?
    [[ $status == 1 ]]
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'printf "line %d failed (status %d): %s\n" "$LINENO" "$?" "$BASH_COMMAND" >&2' ERR

[[ $(device 'cat /proc/sys/kernel/random/boot_id') == "$expected_boot" ]]
device dmesg >"$out/dmesg-before.log"
[[ -s $out/dmesg-before.log ]]
if rg -iq "$faults" "$out/dmesg-before.log"; then exit 90; fi
device "$cli show --json" >"$out/containers-before.json"
jq -e --arg name "$candidate" 'all(.running[]; .name != $name)' "$out/containers-before.json" >/dev/null
device 'dumpsys window | grep mCurrentFocus' >"$out/foreground-before.txt"
rg -Fq "$launcher" "$out/foreground-before.txt"
device "sha256sum '$hostpid'; readlink /proc/self/ns/time" >"$out/host-identity.txt"
[[ -s $out/host-identity.txt ]]

"${adb[@]}" shell -n 'exec timeout -k 1s 400s dmesg -W' >"$out/dmesg-live.log" 2>&1 &
monitor=$!
sleep .25
check
stage=$(device "mktemp -d '$prefix/prime2.XXXXXX'")
[[ $stage =~ ^/data/local/tmp/mmga-kde-clvk3-20261129/prime2\.[[:alnum:]]{6}$ ]]
started=1
device "$cli --name=$candidate start" >"$out/start-container.txt" 2>&1
target=$(device "$cli --name=$candidate pid")
[[ $target =~ ^[1-9][0-9]+$ ]]
app=/var/tmp/mmga-prime2-${stage##*.}
app_out=/proc/$target/root$app
codec_ipc=$app_out/codec
device "mkdir -m 0755 '$app_out' && chown 62000:62000 '$app_out' &&
    mkdir -m 0750 '$codec_ipc' && chown 0:62000 '$codec_ipc'"
for input in avc.mp4 probe-prime2-decode trace-va-submit.so libgallium_drv_video.so libtva_drm_shim_wayland.so; do
    timeout -k 2s 25s "${adb[@]}" push "$inputs/$input" "$app_out/$input" >>"$out/push-inputs.txt" 2>&1
done
timeout -k 2s 25s "${adb[@]}" push "$inputs/termux-va" "$stage/termux-va" >>"$out/push-inputs.txt" 2>&1
device "chmod 0755 '$stage/termux-va' '$app_out/probe-prime2-decode' &&
    ln -s libgallium_drv_video.so '$app_out/termuxva_drv_video.so' &&
    sha256sum '$app_out/avc.mp4' '$app_out/probe-prime2-decode' '$app_out/trace-va-submit.so' \
        '$app_out/libgallium_drv_video.so' '$app_out/libtva_drm_shim_wayland.so' '$stage/termux-va'" \
    >"$out/device-inputs.sha256"
(cd "$inputs" && sha256sum avc.mp4 probe-prime2-decode trace-va-submit.so \
    libgallium_drv_video.so libtva_drm_shim_wayland.so termux-va) >"$out/local-inputs.sha256"
diff -u <(cut -d ' ' -f1 "$out/local-inputs.sha256") <(cut -d ' ' -f1 "$out/device-inputs.sha256")
guest="$hostpid --target-pid $target --uid 62000 --gid 62000 --groups 786,1000 --chdir $app --vaapi-devices --"
device "$guest /usr/bin/env -i PATH=/usr/bin:/bin LC_ALL=C.UTF-8 /bin/sh -ec '
    id
    readlink /proc/self/ns/time
    test -c /dev/mali0 && test -c /dev/dma_heap/system
    test -z \"\$(find /dev -name \"video*\" -print)\"
    ldd ./probe-prime2-decode ./trace-va-submit.so ./libgallium_drv_video.so
'" >"$out/guest-identity.txt" 2>&1
if rg -q 'not found' "$out/guest-identity.txt"; then exit 91; fi

run_probe() {
    local label=$1 depth=$2 validation=$3 mesa_timing=1 args status=0
    check
    [[ $(read_device 'cat /proc/sys/kernel/random/boot_id') == "$expected_boot" ]]
    if (( validation )); then
        args="$app/avc.mp4 $app/$label.nv12"
        mesa_timing=0
    else
        args="--export-only $app/avc.mp4"
    fi
    device "test ! -S '$codec_ipc/termux-va.sock' || exit 1
        nohup env TERMUX_VA_DECODER_TIMING=1 '$stage/termux-va' --sock '$codec_ipc' -t \
            >'$stage/$label.codec.log' 2>&1 </dev/null & printf '%s\\n' \$! >'$stage/codec.pid'"
    for _ in {1..20}; do
        check
        if device "test -S '$codec_ipc/termux-va.sock'"; then break; fi
        sleep .15
    done
    device "test -S '$codec_ipc/termux-va.sock' &&
        chown 0:62000 '$codec_ipc/termux-va.sock' && chmod 0660 '$codec_ipc/termux-va.sock' &&
        read p < '$stage/codec.pid' && test /proc/\$p/exe -ef '$stage/termux-va' &&
        tr '\\000' '\\n' </proc/\$p/cmdline | grep -Fxq '$codec_ipc' &&
        printf '%s\\n' \"\$p\" && readlink /proc/\$p/ns/time" >"$out/$label.codec-owner.txt"
    local time_ns
    time_ns=$(sed -n '2p' "$out/$label.codec-owner.txt")
    [[ $time_ns =~ ^time:\[[0-9]+\]$ ]]
    rg -Fxq "$time_ns" "$out/guest-identity.txt"
    printf 'Running %s\n' "$label"
    timeout -k 2s 44s "${adb[@]}" shell -T "$guest /usr/bin/env -i PATH=/usr/bin:/bin LC_ALL=C.UTF-8 \
        LD_PRELOAD=$app/trace-va-submit.so:$app/libtva_drm_shim_wayland.so \
        LIBVA_DRIVER_NAME=termuxva LIBVA_DRIVERS_PATH=$app TERMUX_VA_SOCKET=$app/codec/termux-va.sock \
        TERMUX_VA_BRIDGE=1 TERMUX_VA_GPU_BACKEND=sw TERMUX_VA_SHM_ON_CONTROL=1 GALLIUM_DRIVER=softpipe \
        DMD_VA_CONTIGUOUS_DMABUF=1 TERMUX_VA_DECODER_TIMING=$mesa_timing \
        /usr/bin/timeout -k 2s 40s $app/probe-prime2-decode --queue-depth $depth $args" \
        >"$out/$label.stdout" 2>"$out/$label.stderr" &
    client=$!
    while kill -0 "$client" 2>/dev/null; do
        check
        sleep .2
    done
    wait "$client" || status=$?
    client=
    check
    if ! stop_codec >>"$out/stop-codec.txt" 2>&1; then
        stop_codec >>"$out/stop-codec.txt" 2>&1
    fi
    timeout -k 2s 15s "${adb[@]}" pull "$stage/$label.codec.log" "$out/$label.codec.log" >>"$out/pull-codec.txt" 2>&1
    printf '%d\n' "$status" >"$out/$label.exit"
    [[ $status == 0 ]]
    rg -qx 'PRIME2 PASS frames=300' "$out/$label.stdout"
    rg -Fq 'c2.mtk.avc.decoder' "$out/$label.codec.log"
    rg -Fq 'SHM memfd sent over control socket' "$out/$label.codec.log"
    if (( validation )); then
        read_device "stat -c %s '$app_out/$label.nv12' && sha256sum '$app_out/$label.nv12'" >"$out/$label.nv12.sha256"
        test "$(sed -n '1p' "$out/$label.nv12.sha256")" -eq $((640 * 360 * 3 / 2 * 300))
    fi
}

run_probe verify-1 1 1
run_probe verify-2 2 1
software_sha=$(sha256sum "$inputs/software.nv12" | cut -d ' ' -f1)
printf '%s\n' "$software_sha" >"$out/software.sha256"
one_sha=$(sed -n '2s/ .*//p' "$out/verify-1.nv12.sha256")
two_sha=$(sed -n '2s/ .*//p' "$out/verify-2.nv12.sha256")
if [[ $one_sha != "$software_sha" || $two_sha != "$software_sha" ]]; then
    timeout -k 2s 25s "${adb[@]}" pull "$app_out/verify-1.nv12" "$out/verify-1.nv12" >"$out/pull-mismatch.txt" 2>&1
    if [[ $two_sha != "$one_sha" ]]; then
        timeout -k 2s 25s "${adb[@]}" pull "$app_out/verify-2.nv12" "$out/verify-2.nv12" >>"$out/pull-mismatch.txt" 2>&1
    fi
    exit 92
fi
device "rm '$app_out/verify-1.nv12' '$app_out/verify-2.nv12'"
run_probe 01-depth-1 1 0
run_probe 02-depth-2 2 0
run_probe 03-depth-2 2 0
run_probe 04-depth-1 1 0
