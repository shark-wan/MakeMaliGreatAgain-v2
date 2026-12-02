#!/usr/bin/env bash
set -Eeuo pipefail

[[ $# == 5 && ${MMGA_GPU_SLOT_ACK:-0} == 1 ]] || {
    printf 'usage: MMGA_GPU_SLOT_ACK=1 %s SERIAL BOOT BASELINE CANDIDATE OUTPUT_DIR\n' "$0" >&2
    exit 2
}

serial=$1
boot=$2
baseline=$(realpath -e -- "$3")
candidate_daemon=$(realpath -e -- "$4")
out=$5
project=$(git rev-parse --show-toplevel)
source "$project/scripts/opd2407-fault-boot.sh"
mmga_require_gpu_boot "$boot"

cli=/data/local/Droidspaces/bin/droidspaces
containers=/data/local/Droidspaces/Containers
candidate=mmga-kde-va6-20261129
root=$containers/$candidate/rootfs
assets=$containers/mmga-kde-clvk3-20261129/rootfs/var/tmp/mmga-va-matrix-20261129T063010Z
helper=/data/local/tmp/mmga-kde-clvk3-20261129/hostpid-exec
faults='GPU Fault 0x|CS_FATAL|CS_BUS_FAULT|GPU_SHAREABILITY_FAULT|fatal.*CSF|CSF.*(bus fault|fault|timeout)|KCPU.*(timeout|timed out)|FENCE_(SIGNAL|WAIT).*(timeout|timed out)|kernel BUG|Internal error'
device=(adb -s "$serial")
watch= daemon_job= daemon_pid= daemon_exe= stage= binary_dir=
container_started=0

fail() { printf 'shutdown A/B: %s\n' "$*" >&2; exit 1; }
remote() { timeout -k 2s 15s "${device[@]}" shell -T "$@"; }
container_inventory() { remote "$cli show --json" | jq -e '[.running[] | {name,pid}] | sort_by(.name)'; }
kernel_guard() {
    [[ $(remote cat /proc/sys/kernel/random/boot_id) == "$boot" ]] &&
        kill -0 "$watch" 2>/dev/null &&
        ! grep -Eiq "$faults" "$out/kernel-live.log"
}
send_term() {
    remote "test /proc/$daemon_pid/exe -ef '$daemon_exe' && kill -TERM $daemon_pid"
}

cleanup() {
    local rc=$?
    trap - EXIT ERR
    set +e
    if [[ $(remote cat /proc/sys/kernel/random/boot_id) == "$boot" ]]; then
        if [[ -n $daemon_pid ]]; then
            remote "if test /proc/$daemon_pid/exe -ef '$daemon_exe'; then
                kill -TERM $daemon_pid
                for n in 1 2 3 4 5 6; do
                    test /proc/$daemon_pid/exe -ef '$daemon_exe' || exit 0
                    sleep 1
                done
                test /proc/$daemon_pid/exe -ef '$daemon_exe' && kill -KILL $daemon_pid
            fi" >> "$out/cleanup.log" 2>&1 || rc=1
        fi
        if [[ -n $daemon_job ]]; then
            kill "$daemon_job" 2>/dev/null || true
            wait "$daemon_job" 2>/dev/null || true
        fi
        if ((container_started)); then
            remote "$cli --name=$candidate stop" >> "$out/cleanup.log" 2>&1 || rc=1
        fi
        if [[ $stage =~ ^$root/var/tmp/va-stop\.[A-Za-z0-9]{6}$ ]]; then
            remote "rm -r -- '$stage' && test ! -e '$stage'" >> "$out/cleanup.log" 2>&1 || rc=1
        fi
        if [[ $binary_dir =~ ^/data/local/tmp/mmga-va-stop\.[A-Za-z0-9]{6}$ ]]; then
            remote "rm -r -- '$binary_dir' && test ! -e '$binary_dir'" >> "$out/cleanup.log" 2>&1 || rc=1
        fi
    else
        rc=1
    fi
    if [[ -n $watch ]]; then
        kill "$watch" 2>/dev/null || true
        wait "$watch" 2>/dev/null || true
    fi
    remote dmesg > "$out/kernel-after.log" || rc=1
    if grep -Ei "$faults" "$out/kernel-after.log" "$out/kernel-live.log" > "$out/faults.txt"; then rc=1; fi
    container_inventory > "$out/containers-after.json" || rc=1
    cmp "$out/containers-before.json" "$out/containers-after.json" || rc=1
    remote 'cat /proc/sys/kernel/random/boot_id; cat /proc/gpufreqv2/fix_target_opp_index' > "$out/device-after.txt" || rc=1
    cmp "$out/device-before.txt" "$out/device-after.txt" || rc=1
    if ((rc)); then printf 'RESULT=FAIL\n'; else printf 'RESULT=PASS\n'; fi
    exit "$rc"
}

run_avc() {
    local label=$1
    timeout -k 2s 22s "${device[@]}" shell -T \
        "$va_guest /usr/bin/mmga-vaapi '$inside/ipc/termux-va.sock' ffmpeg -hide_banner \
        -nostdin -loglevel error -xerror -vaapi_device /dev/mali0 -f h264 -framerate 30 \
        -i '$inside/avc.h264' -vf format=nv12,hwupload -frames:v 30 -c:v h264_vaapi \
        -profile:v main -b:v 3M -rc_mode CBR -g 30 -bf 0 -f h264 '$inside/work/$label.h264'" \
        > "$out/$label.ffmpeg.log" 2>&1
    timeout -k 2s 15s "${device[@]}" pull "$stage/work/$label.h264" "$out/$label.h264" >> "$out/transfer.log"
    ffprobe -hide_banner -loglevel error -select_streams v:0 -count_frames \
        -show_entries stream=profile,width,height,nb_read_frames -of default=noprint_wrappers=1 \
        "$out/$label.h264" > "$out/$label.ffprobe"
    for expected in profile=Main width=1280 height=720 nb_read_frames=30; do
        grep -Fxq "$expected" "$out/$label.ffprobe"
    done
    ffmpeg -hide_banner -nostdin -loglevel error -xerror -hwaccel none -c:v h264 \
        -i "$out/$label.h264" -pix_fmt nv12 -f framemd5 "$out/$label.framemd5"
    [[ $(grep -c '^[0-9]' "$out/$label.framemd5") == 30 ]]
}

run_case() {
    local label=$1 elapsed=0 rc=0 marker fatal=no
    daemon_exe=$binary_dir/${label%-*}
    marker=$binary_dir/$label.pid
    kernel_guard || fail "kernel guard before $label"
    remote "test ! -e '$ipc/termux-va.sock' && test ! -L '$ipc/termux-va.sock'"
    timeout -k 2s 70s "${device[@]}" shell -T \
        "echo \$\$ > '$marker'; exec '$daemon_exe' --sock '$ipc' -v -t" \
        > "$out/$label.stdout" 2> "$out/$label.stderr" &
    daemon_job=$!
    for ((elapsed=0; elapsed<100; elapsed++)); do
        if grep -Fq "] listening on $ipc/termux-va.sock" "$out/$label.stderr"; then break; fi
        kill -0 "$daemon_job" 2>/dev/null || fail "$label exited before listening"
        sleep 0.1
    done
    ((elapsed < 100)) || fail "$label did not listen"
    daemon_pid=$(remote "cat '$marker'")
    [[ $daemon_pid =~ ^[1-9][0-9]*$ ]] || fail "invalid $label PID"
    grep -Fq 'encoder catalog: known=0x7e0 hardware=0x660' "$out/$label.stderr"
    remote "test /proc/$daemon_pid/exe -ef '$daemon_exe' && test -S '$ipc/termux-va.sock' && chmod 0666 '$ipc/termux-va.sock'"
    if [[ $label == *-avc ]]; then run_avc "$label"; fi
    kernel_guard || fail "kernel guard before stopping $label"
    send_term
    wait "$daemon_job" || rc=$?
    daemon_job=
    remote "test ! -e '$ipc/termux-va.sock' && test ! -L '$ipc/termux-va.sock' && ! test /proc/$daemon_pid/exe -ef '$daemon_exe'"
    grep -Fq 'termux-va exiting' "$out/$label.stderr"
    if [[ $label == *-avc ]]; then
        grep -Fq 'selected encoder: c2.mtk.avc.encoder' "$out/$label.stderr"
        grep -Fq 'encoder session end: 30 units in, 30 packets out' "$out/$label.stderr"
    else
        ! grep -Fq 'client connected' "$out/$label.stderr"
    fi
    # Bionic emits the initiating fatal signal in the daemon PID before crash_dump logs.
    remote "logcat -b all -d -v threadtime -t 1800 | grep -E '^[0-9-]+ +[0-9:.]+ +$daemon_pid +[0-9]+ .+Fatal signal' || true" \
        > "$out/$label.fatal.log"
    if grep -Eiq 'SIGABRT|passed to free' "$out/$label.stderr" "$out/$label.fatal.log"; then
        fatal=yes
    fi
    printf '%s\t%s\t%s\t%s\tyes\tyes\n' "$label" "$daemon_pid" "$rc" "$fatal" | tee -a "$out/status.tsv"
    daemon_pid=
    kernel_guard || fail "kernel guard after $label"
}

mkdir -- "$out"
[[ $(remote id -u) == 0 && $(remote getprop ro.product.model) == OPD2407 ]] || fail 'expected OPD2407 root ADB'
remote 'cat /proc/sys/kernel/random/boot_id; cat /proc/gpufreqv2/fix_target_opp_index' > "$out/device-before.txt"
[[ $(head -1 "$out/device-before.txt") == "$boot" ]] || fail 'unexpected boot'
grep -Fxq '[GPUFREQ-DEBUG] fix GPU OPP index is disabled' "$out/device-before.txt"
container_inventory > "$out/containers-before.json"
jq -e --arg name "$candidate" 'all(.[]; .name != $name)' "$out/containers-before.json" >/dev/null
remote dmesg > "$out/kernel-before.log"
! grep -Eiq "$faults" "$out/kernel-before.log" || fail 'kernel preflight failed'
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'printf "shutdown A/B: line %s: %s\n" "$LINENO" "$BASH_COMMAND" >&2' ERR

"${device[@]}" shell -n 'exec timeout -k 1s 240s dmesg -W' > "$out/kernel-live.log" 2>&1 &
watch=$!
stage=$(remote "mktemp -d '$root/var/tmp/va-stop.XXXXXX'")
[[ $stage =~ ^$root/var/tmp/va-stop\.[A-Za-z0-9]{6}$ ]]
binary_dir=$(remote 'mktemp -d /data/local/tmp/mmga-va-stop.XXXXXX')
[[ $binary_dir =~ ^/data/local/tmp/mmga-va-stop\.[A-Za-z0-9]{6}$ ]]
inside=${stage#"$root"}
remote "chmod 0755 '$stage'; cp -a '$assets/lib' '$stage/lib'; cp -p '$assets/fixtures/avc.h264' '$stage/avc.h264';
    mkdir -m 0755 '$stage/ipc' '$stage/bin' '$stage/work'; cp -p '$assets/bin/ffmpeg' '$stage/bin/ffmpeg';
    chown 62000:62000 '$stage/work'"
"${device[@]}" push "$baseline" "$binary_dir/baseline" >> "$out/transfer.log"
"${device[@]}" push "$candidate_daemon" "$binary_dir/candidate" >> "$out/transfer.log"
remote "chmod 0755 '$binary_dir/baseline' '$binary_dir/candidate'; cd '$binary_dir'; sha256sum baseline candidate" > "$out/device-daemons.sha256"
{
    printf '%s  baseline\n' "$(sha256sum -- "$baseline" | cut -d' ' -f1)"
    printf '%s  candidate\n' "$(sha256sum -- "$candidate_daemon" | cut -d' ' -f1)"
} > "$out/kubuntu-daemons.sha256"
cmp "$out/device-daemons.sha256" "$out/kubuntu-daemons.sha256"
remote "cd '$stage'; sha256sum bin/ffmpeg avc.h264 '$helper'" > "$out/guest-inputs.sha256"

container_started=1
remote "$cli --name=$candidate start" > "$out/container-start.log"
target=$(remote "$cli --name=$candidate pid")
[[ $target =~ ^[1-9][0-9]*$ ]]
ipc=/proc/$target/root$inside/ipc
va_guest="$helper --target-pid $target --uid 62000 --gid 62000 --groups 786,1000 --chdir '$inside' --vaapi-devices -- /usr/bin/env -i PATH='$inside/bin:/usr/bin:/bin' LC_ALL=C LD_LIBRARY_PATH='$inside/lib'"
remote "$va_guest /bin/sh -ec 'id; dpkg-query -W mmga-vaapi; sha256sum -c /usr/share/doc/mmga-vaapi/runtime.sha256'" > "$out/guest.log"

printf 'case\tandroid_pid\texit_status\tsigabrt\tsocket_bound\tsocket_unlinked\n' > "$out/status.tsv"
for label in baseline-idle candidate-idle baseline-avc candidate-avc; do run_case "$label"; done
awk -F '\t' '
    $1 ~ /^baseline-/ && !(($3 == 0 && $4 == "no") || ($3 == 134 && $4 == "yes")) { exit 1 }
    $1 == "baseline-avc" && !($3 == 134 && $4 == "yes") { exit 1 }
    $1 ~ /^candidate-/ && !($3 == 0 && $4 == "no") { exit 1 }
    END { if (NR != 5) exit 1 }
' "$out/status.tsv" || fail 'exit results did not reproduce the baseline AVC abort and candidate clean exit'
