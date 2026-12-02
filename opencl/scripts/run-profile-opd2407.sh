#!/usr/bin/env bash
# Run from the outer Debian container with a verified, disposable rootfs.
set -euo pipefail
umask 022

fail() { printf 'run-profile-opd2407: %s\n' "$*" >&2; exit 1; }
[[ $# == 4 ]] || fail 'usage: run-profile-opd2407.sh VERIFY_DIR ANDROID_ELF_OR_DASH DEBIAN_ELF HOSTPID_ELF'
[[ ${MMGA_GPU_SLOT_ACK:-0} == 1 ]] || fail 'reserve an exclusive GPU test window first'
[[ ${MMGA_PROFILE_BOOT_ID:-} =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] ||
    fail 'pin the released Android boot with MMGA_PROFILE_BOOT_ID'
local_size=${MMGA_PROFILE_LOCAL_SIZE:-}
timing=${MMGA_PROFILE_TIMING:-event}
fixed_opp=${MMGA_PROFILE_FIXED_OPP:-}
enqueue_trace=${MMGA_PROFILE_CLVK_ENQUEUE_TRACE:-0}
case $timing in
    event|profile-batch|wall|wall-batch|wall-ab|wall-clvk-ab|profile-clvk-ab) ;;
    *) fail 'invalid MMGA_PROFILE_TIMING' ;;
esac
native_canary=1
if [[ $timing == profile-clvk-ab || ( $timing == wall-clvk-ab && $2 == - ) ]]; then
    native_canary=0
fi
[[ -z $fixed_opp || ( $fixed_opp == 0 && $timing == wall-ab ) ]] ||
    fail 'MMGA_PROFILE_FIXED_OPP=0 requires wall-ab'
[[ $enqueue_trace == 0 || ( $enqueue_trace == 1 && $timing == wall-clvk-ab ) ]] ||
    fail 'MMGA_PROFILE_CLVK_ENQUEUE_TRACE=1 requires wall-clvk-ab'
if [[ -n $local_size ]]; then
    [[ $local_size =~ ^[1-9][0-9]{0,4}$ ]] && ((65536 % local_size == 0)) ||
        fail 'MMGA_PROFILE_LOCAL_SIZE must be a positive divisor of 65536'
fi
project=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
source "$project/scripts/opd2407-fault-boot.sh"
verify=$(realpath -e -- "$1")
root=$verify/root
[[ $verify =~ ^[A-Za-z0-9._/-]+$ && $verify == "$project"/build/rootfs-verify/* &&
    -d $root && ! -L $root ]] || fail 'use a disposable verified rootfs'
grep -Eq '^[^ ]+ PASS: ' "$verify/verify.log" || fail 'rootfs verifier did not pass'
[[ -c /dev/mali0 && -d /dev/dma_heap && -d $root/proc && -d $root/tmp ]] ||
    fail 'Mali device or mount path unavailable'
artifacts=("$3" "$4")
if ((native_canary)); then
    artifacts+=("$2")
fi
for artifact in "${artifacts[@]}"; do
    [[ -f $artifact && -x $artifact ]] || fail "not a staged executable: $artifact"
done
check_clvk_input() {
    local path=$1 expected=$2 hash
    [[ -f $path && $expected =~ ^[0-9a-f]{64}$ ]] || fail "invalid clvk input: $path"
    hash=$(sha256sum -- "$path")
    [[ ${hash%% *} == "$expected" ]] || fail "clvk checksum mismatch: $path"
    readelf -Wh "$path" | grep -q 'Machine:.*AArch64' || fail "clvk is not AArch64: $path"
    readelf -Wd "$path" | grep -Fq 'Library soname: [libOpenCL.so.1]' ||
        fail "clvk has the wrong SONAME: $path"
}
if [[ $timing == wall-clvk-ab || $timing == profile-clvk-ab ]]; then
    baseline=$(realpath -e -- "${MMGA_PROFILE_CLVK_BASELINE:?set the staged clvk baseline}")
    baseline_sha=${MMGA_PROFILE_CLVK_BASELINE_SHA256:?pin the baseline SHA-256}
    candidate=$(realpath -e -- "${MMGA_PROFILE_CLVK_CANDIDATE:?set the staged clvk candidate}")
    candidate_sha=${MMGA_PROFILE_CLVK_CANDIDATE_SHA256:?pin the candidate SHA-256}
    if [[ $enqueue_trace == 1 ]]; then
        [[ $baseline_sha == "$candidate_sha" ]] || fail 'trace A/B must use the same clvk binary'
    else
        [[ $baseline_sha != "$candidate_sha" ]] || fail 'clvk inputs must differ'
    fi
    check_clvk_input "$baseline" "$baseline_sha"
    check_clvk_input "$candidate" "$candidate_sha"
fi
vendor=$(<"$root/etc/OpenCL/vendors/mmga-clvk.icd")
panvk=/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so
case $vendor in
    /usr/lib/aarch64-linux-gnu/mmga/libclvk.so|/opt/mmga/opencl/lib/libclvk.so) ;;
    *) fail 'unexpected clvk path' ;;
esac
for library in "$vendor" "$panvk"; do
    expected=$(awk -v library="$library" '$2 == library { print $1 }' \
        "$verify/clvk.sha256" "$verify/binaries.sha256")
    actual=$(sha256sum -- "$root$library")
    [[ ${actual%% *} == "$expected" ]] || fail "driver hash mismatch: $library"
done
jq -e --arg library "$panvk" '.ICD.library_path == $library' \
    "$root/usr/share/vulkan/icd.d/mmga-panvk.json" >/dev/null ||
    fail 'unexpected Vulkan ICD'

export ADB_SERVER_SOCKET=${ADB_SERVER_SOCKET:-tcp:127.0.0.1:15037}
device=(adb -s "${ANDROID_SERIAL:?set the reserved OPD2407 serial}")
remote() { timeout 8s "${device[@]}" shell -n "$@"; }
[[ $(remote id -u) == 0 && $(remote getprop ro.product.model) == OPD2407 ]] ||
    fail 'expected OPD2407 root ADB'
boot_id=$(remote cat /proc/sys/kernel/random/boot_id) || fail 'could not read Android boot'
mmga_require_gpu_boot "$boot_id" || exit 1
[[ $boot_id == "$MMGA_PROFILE_BOOT_ID" ]] || fail 'boot differs from MMGA_PROFILE_BOOT_ID'
native_libraries=/vendor/lib64/egl:/vendor/lib64
native_preload=
if ((native_canary)) &&
    readelf -d -- "$2" | grep -F 'Shared library: [libGLES_mali.so]' >/dev/null; then
    native_preload=/apex/com.android.vndk.v34/lib64/android.hardware.graphics.common-V4-ndk.so
    remote test -r "$native_preload" ||
        fail 'VNDK 34 is required by the stock Mali library'
fi
pid=$(remote '/data/local/Droidspaces/bin/droidspaces --name=Debian pid')
[[ $pid =~ ^[1-9][0-9]*$ ]] || fail 'main Debian is not running'
host_pid_ns=$(remote 'readlink /proc/1/ns/pid')
[[ $host_pid_ns =~ ^pid:\[([1-9][0-9]*)\]$ ]] || fail 'cannot identify Android initial PID namespace'
host_pid_inode=${BASH_REMATCH[1]}
stamp=$(date -u +%Y%m%dT%H%M%SZ)
mkdir -p "$project/build/opencl/smoke-evidence"
evidence=$(mktemp -d "$project/build/opencl/smoke-evidence/opd2407-profile-$stamp.XXXXXXXX")
printf 'evidence=%s\n' "$evidence"
faults='GPU Fault 0x|CS_FATAL|CS_BUS_FAULT|GPU_SHAREABILITY_FAULT|fatal.*CSF|CSF.*(bus fault|fault|timeout)|KCPU.*(timeout|timed out)|FENCE_(SIGNAL|WAIT).*(timeout|timed out)|kernel BUG|Internal error'
capture_kernel() {
    [[ $(remote cat /proc/sys/kernel/random/boot_id) == "$MMGA_PROFILE_BOOT_ID" ]] ||
        fail "boot changed or became unavailable: $evidence"
    remote dmesg > "$evidence/$1.kernel.log" || fail "dmesg unavailable: $evidence"
    [[ -s $evidence/$1.kernel.log ]] || fail "empty dmesg: $evidence"
    if grep -Eiq "$faults" "$evidence/$1.kernel.log"; then
        fail "kernel fault matched; no further GPU tests: $evidence"
    fi
}
capture_kernel preflight

fix_node=/proc/gpufreqv2/fix_target_opp_index
freq_status=/proc/gpufreqv2/gpufreq_status
fix_disabled='[GPUFREQ-DEBUG] fix GPU OPP index is disabled'
fix_enabled='[GPUFREQ-DEBUG] fix GPU OPP index: 0'
restore_due=0
frequency_watcher=
if [[ -n $fixed_opp ]]; then
    remote cat "$fix_node" > "$evidence/gpu-opp-before.txt"
    grep -Fxq "$fix_disabled" "$evidence/gpu-opp-before.txt" ||
        fail 'GPU OPP override already in use or unavailable'
fi

restore_frequency() {
    local attempt
    for attempt in 1 2 3; do
        # The override is scoped to a kernel boot. Only inspect a replacement boot.
        if remote "
            current_boot=\$(cat /proc/sys/kernel/random/boot_id) || exit 1
            echo \"\$current_boot\"
            fix=\$(cat $fix_node) || exit 1
            if [ \"\$current_boot\" = '$boot_id' ] && [ \"\$fix\" = '$fix_enabled' ]; then
                echo -1 > $fix_node || exit 1
                fix=\$(cat $fix_node) || exit 1
            fi
            echo \"\$fix\"
            [ \"\$fix\" = '$fix_disabled' ]
        " > "$evidence/gpu-opp-after.txt"; then
            restore_due=0
            grep -Fxq "$boot_id" "$evidence/gpu-opp-after.txt"
            return
        fi
    done
    printf 'Could not verify GPU OPP restoration: %s\n' "$evidence/gpu-opp-after.txt" >&2
    return 1
}

stop_frequency_watcher() {
    [[ -n $frequency_watcher ]] || return 0
    remote "
        [ -r $frequency_marker ] || exit 0
        read -r p <$frequency_marker
        case \$p in ''|*[!0-9]*) exit 1;; esac
        if [ -r /proc/\$p/cmdline ] &&
            tr '\\000' '\\n' </proc/\$p/cmdline | grep -Fxq -- $frequency_marker; then
            kill -TERM \$p || exit 1
        fi
        rm -f -- $frequency_marker
    " || return 1
    wait "$frequency_watcher" 2>/dev/null || true
    frequency_watcher=
}

linux_dir=$(mktemp -d "$root/tmp/mmga-profile.XXXXXXXX")
inside=${linux_dir#"$root"}
android_dir=$(remote 'mktemp -d /data/local/tmp/mmga-profile.XXXXXXXX')
[[ $android_dir =~ ^/data/local/tmp/mmga-profile\.[a-zA-Z0-9]{8}$ ]] ||
    fail 'invalid Android staging path'
frequency_marker=$android_dir/frequency.pid
watcher=
active=
end_active() {
    [[ -n $active ]] || return 0
    local marker=$active/pid expected_name=$active/profile
    if [[ $active == "$inside"* ]]; then
        # The PID file is inside the disposable chroot beneath Debian's root.
        marker=/proc/$pid/root$root$active/pid
    fi
    remote "test -r $marker || exit 0; read p <$marker;
        case \$p in ''|*[!0-9]*) exit 1;; esac
        tr '\\000' '\\n' </proc/\$p/cmdline | grep -Fxq -- $expected_name &&
        kill -TERM \$p" >/dev/null 2>&1 || true
}
cleanup() {
    local status=$?
    end_active
    stop_frequency_watcher || status=1
    if ((restore_due)); then
        restore_frequency || status=1
    fi
    if [[ -n $watcher ]]; then
        kill "$watcher" 2>/dev/null || true
        wait "$watcher" 2>/dev/null || true
    fi
    remote "rm -f -- $android_dir/profile $android_dir/entry $android_dir/pid $android_dir/*.bin;
        rmdir $android_dir" >/dev/null 2>&1 || true
    exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
chmod 0755 "$linux_dir"
install -m 0755 -- "$3" "$linux_dir/run-profile"
install -d -o 62000 -g 62000 -m 0700 -- "$linux_dir/run"
ln -s ../run-profile "$linux_dir/run/profile"
if [[ $timing == wall-clvk-ab || $timing == profile-clvk-ab ]]; then
    install -m 0644 -- "$baseline" "$linux_dir/libclvk-baseline.so"
    install -m 0644 -- "$candidate" "$linux_dir/libclvk-candidate.so"
    install -d -m 0755 -- "$linux_dir/icd-baseline" "$linux_dir/icd-candidate"
    printf '%s\n' "$inside/libclvk-baseline.so" > "$linux_dir/icd-baseline/mmga-clvk.icd"
    printf '%s\n' "$inside/libclvk-candidate.so" > "$linux_dir/icd-candidate/mmga-clvk.icd"
fi
[[ -e $root/dev/mali0 ]] || touch "$root/dev/mali0"
mkdir -p "$root/dev/dma_heap"
"${device[@]}" push "$4" "$android_dir/entry" >/dev/null
remote "chmod 755 $android_dir/entry"
if ((native_canary)); then
    "${device[@]}" push "$2" "$android_dir/profile" >/dev/null
    remote "chmod 755 $android_dir/profile"
fi
{
    printf 'android_boot_id=%s\nhost_pid_namespace=%s\n' "$MMGA_PROFILE_BOOT_ID" "$host_pid_ns"
    cat "$verify/artifact.sha256" "$verify/binaries.sha256" "$verify/clvk.sha256"
    sha256sum -- "${artifacts[@]}"
    if ((native_canary)); then
        remote sha256sum /vendor/lib64/libOpenCL.so
        remote sha256sum /vendor/lib64/egl/libGLES_mali.so
        printf 'android_LD_LIBRARY_PATH=%s\n' "$native_libraries"
        printf 'android_LD_PRELOAD=%s\n' "$native_preload"
    fi
    printf 'CLVK_QUEUE_PROFILING_USE_TIMESTAMP_QUERIES=1\n'
    printf 'requested_local_size=%s\n' "${local_size:-auto}"
    printf 'timing=%s\n' "$timing"
    printf 'android_native_canary=%s\n' "$native_canary"
    printf 'fixed_gpu_opp=%s\n' "${fixed_opp:-disabled}"
    printf 'clvk_enqueue_trace_candidate=%s\n' "$enqueue_trace"
    if [[ $timing == wall-clvk-ab || $timing == profile-clvk-ab ]]; then sha256sum -- "$baseline" "$candidate"; fi
} > "$evidence/preflight.txt"

"${device[@]}" shell -n 'exec timeout -k 1s 180s dmesg -W' > "$evidence/kernel-live.log" 2>&1 &
watcher=$!
sleep 1

run() {
    local side=$1 label=$2 samples=$3 mode=$4
    local job timing_option status=0 guard_failed=0 icd=default attempt trace=0
    local native_options=
    case $mode in
        event) timing_option=--profile ;;
        profile-batch) timing_option=--profile-batch ;;
        wall) timing_option=--wall ;;
        wall-batch) timing_option=--wall-batch ;;
        *) fail "unsupported sample mode: $mode" ;;
    esac
    case $side in
        baseline|candidate) icd="$inside/icd-$side" ;;
    esac
    [[ $side != candidate ]] || trace=$enqueue_trace
    [[ -z $local_size ]] || native_options="--local-size $local_size"
    capture_kernel "$label-before"
    kill -0 "$watcher" 2>/dev/null && ! grep -Eiq "$faults" "$evidence/kernel-live.log" ||
        fail "kernel follower failed before $label"
    remote 'printf "load="; cat /proc/loadavg; printf "cpu_khz=";
        cat /sys/devices/system/cpu/cpu*/cpufreq/scaling_cur_freq 2>/dev/null | paste -sd, -;
        for p in /sys/class/devfreq/*; do
            case "$p" in *gpu*|*mali*) printf "%s:" "$p"; cat "$p/cur_freq" 2>/dev/null || true;; esac
        done
        for p in /sys/class/thermal/thermal_zone*; do
            read -r type <"$p/type" || continue
            case "$type" in
                *gpu*|*soc*|*skin*|*batt*) printf "%s:" "$type"; cat "$p/temp" 2>/dev/null || true;;
            esac
        done' > "$evidence/$label.state.txt"
    if ((restore_due)); then
        "${device[@]}" shell -n "exec sh -c '
            echo \$\$ > \"\$1\" || exit 1
            # Bound this loop even when the ADB connection is lost.
            i=0
            while [ \$i -lt 2000 ]; do
                while IFS= read -r line; do
                    case \"\$line\" in \"[GPU   REALOPP]\"*) printf \"%s\\n\" \"\$line\"; break;; esac
                done < $freq_status
                sleep 0.01
                i=\$((i + 1))
            done
        ' mmga-profile-frequency $frequency_marker" > "$evidence/$label.freq" 2>&1 &
        frequency_watcher=$!
        # Start the sampler before launching short dispatch processes.
        for attempt in {1..20}; do
            [[ -s $evidence/$label.freq ]] && break
            kill -0 "$frequency_watcher" 2>/dev/null || break
            sleep 0.02
        done
        grep -Fq '[GPU   REALOPP]' "$evidence/$label.freq" ||
            fail "GPU frequency sampler could not start: $label"
    fi
    if [[ $side == android ]]; then
        active=$android_dir
        timeout -k 2s 20s "${device[@]}" shell -n \
            "cd $android_dir && exec /system/bin/timeout -k 2s 15s /system/bin/sh -c '
            echo \$\$ > pid
            exec env LD_LIBRARY_PATH=$native_libraries LD_PRELOAD=$native_preload \
                $android_dir/profile $label.bin $timing_option $samples $native_options
            '" > "$evidence/$label.log" 2>&1 &
    else
        active=$inside/run
        timeout -k 2s 20s "${device[@]}" shell -T \
            "$android_dir/entry --target-pid $pid --chdir / -- /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin /usr/bin/unshare --mount \
                --propagation private /bin/bash -s -- $root $inside $host_pid_inode $label $samples ${local_size:-auto} $timing_option $icd $trace" \
            > "$evidence/$label.log" 2> "$evidence/$label.stderr" <<'INNER' &
set -euo pipefail
root=$1
inside=$2
mount --bind /dev/mali0 "$root/dev/mali0"
mount --bind /dev/dma_heap "$root/dev/dma_heap"
mount --bind /proc "$root/proc"
exec chroot "$root" /usr/bin/setpriv --reuid 62000 --regid 62000 --groups 786 --no-new-privs \
    /usr/bin/env -i PATH=/usr/bin:/bin HOME="$inside/run" XDG_RUNTIME_DIR="$inside/run" \
    VK_DRIVER_FILES=/usr/share/vulkan/icd.d/mmga-panvk.json CLVK_QUEUE_PROFILING_USE_TIMESTAMP_QUERIES=1 \
    MMGA_CLVK_ENQUEUE_TRACE="${9}" \
    /usr/bin/timeout -k 2s 15s /bin/bash -c '
        set -eu
        [ "$(readlink /proc/self/ns/pid)" = "pid:[$2]" ]
        cd "$1/run"
        echo "$$" > pid
        args=("$3.bin" "$6" "$4")
        [ "$5" = auto ] || args+=(--local-size "$5")
        if [ "$7" != default ]; then
            export OCL_ICD_VENDORS="$7"
            printf "PROFILE_ICD=%s\n" "$7"
        fi
        exec "$1/run/profile" "${args[@]}"
    ' bash "$inside" "$3" "$4" "$5" "$6" "$7" "$8"
INNER
    fi
    job=$!
    while kill -0 "$job" 2>/dev/null; do
        if ! kill -0 "$watcher" 2>/dev/null || grep -Eiq "$faults" "$evidence/kernel-live.log"; then
            guard_failed=1
            end_active
        fi
        sleep 0.1
    done
    wait "$job" || status=$?
    stop_frequency_watcher || fail "GPU frequency sampler could not stop: $label"
    if [[ $side != android ]]; then
        # ADB can deliver stderr trace data between two chunks of one stdout row.
        printf '\n' >> "$evidence/$label.log"
        cat -- "$evidence/$label.stderr" >> "$evidence/$label.log"
    fi
    active=
    sleep 0.3
    capture_kernel "$label-after"
    ((guard_failed == 0)) && kill -0 "$watcher" 2>/dev/null &&
        ! grep -Eiq "$faults" "$evidence/kernel-live.log" || fail "kernel guard interrupted $label"
    ((status == 0)) || fail "$label exited $status: $evidence/$label.log"
    grep -Fxq 'VECTOR_ADD_RESULT=PASS' "$evidence/$label.log" || fail "invalid output: $label"
    if [[ $icd != default ]]; then
        grep -Fxq "PROFILE_ICD=$icd" "$evidence/$label.log" || fail "missing ICD identity in $label"
    fi
    if [[ $trace == 1 ]]; then
        grep -Eq '^MMGA_ENQUEUE_DROPPED=[0-9]+,0$' "$evidence/$label.log" ||
            fail "missing complete enqueue trace in $label"
    fi
    if [[ $mode == wall-batch || $mode == profile-batch ]]; then
        grep -Fxq 'PROFILE_BATCH_SIZE=8' "$evidence/$label.log" ||
            fail "missing expected batch size in $label"
    fi
    if [[ -n $local_size ]]; then
        grep -Fxq "PROFILE_LOCAL_SIZE=$local_size" "$evidence/$label.log" ||
            fail "missing expected local size in $label"
    fi
    if [[ $side == android ]]; then
        "${device[@]}" pull "$android_dir/$label.bin" "$evidence/$label.bin" >/dev/null
    else
        cp -- "$linux_dir/run/$label.bin" "$evidence/$label.bin"
    fi
    printf '%s\t%s\t%s\n' "$label" "$side" "$mode" >> "$evidence/run-order.tsv"
    printf '%s pass\n' "$label"
}

run_pair() {
    local prefix=$1 mode=$2 first=$3
    if [[ $first == android ]]; then
        run android "$prefix-android" 100 "$mode"
        run clvk "$prefix-clvk" 100 "$mode"
    else
        run clvk "$prefix-clvk" 100 "$mode"
        run android "$prefix-android" 100 "$mode"
    fi
}

summarize() {
    local mode=$1 prefix=$2 output=$3 pair
    local options=()
    [[ $mode == event ]] || options+=("--$mode")
    for pair in 01 02 03 04; do
        options+=(--pair "$evidence/$prefix$pair-android.log" "$evidence/$prefix$pair-clvk.log")
    done
    python3 "$project/opencl/scripts/summarize-profile.py" "${options[@]}" | tee "$evidence/$output"
}

printf 'label\tside\tmode\n' > "$evidence/run-order.tsv"
if ((native_canary)); then
    if [[ $timing == wall-ab || $timing == wall-clvk-ab ]]; then
        run android smoke 5 wall-batch
    else
        run android smoke 5 "$timing"
    fi
    grep -Fxq 'OPENCL_PLATFORM=ARM Platform' "$evidence/smoke.log" &&
        grep -Eq '^OPENCL_DEVICE=Mali-G615' "$evidence/smoke.log" ||
        fail 'native probe did not report the stock ARM Mali-G615 platform'
fi
if [[ $timing == wall-ab ]]; then
    if [[ -n $fixed_opp ]]; then
        restore_due=1
        remote "
            [ \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot_id' ] &&
            [ \"\$(cat $fix_node)\" = '$fix_disabled' ] &&
            echo 0 > $fix_node && cat $fix_node && cat $freq_status
        " > "$evidence/gpu-opp-locked.txt"
        grep -Fxq "$fix_enabled" "$evidence/gpu-opp-locked.txt" &&
            grep -Eq '^\[GPU +OPP\] +Index: +0, Freq: +1400000,' "$evidence/gpu-opp-locked.txt" ||
            fail 'GPU OPP 0 did not resolve to 1.4 GHz'
    fi
    # Balance both the first mode and the first driver within each mode.
    run_pair wall-01 wall android
    run_pair batch-01 wall-batch clvk
    run_pair batch-02 wall-batch android
    run_pair wall-02 wall clvk
    run_pair wall-03 wall clvk
    run_pair batch-03 wall-batch android
    run_pair batch-04 wall-batch clvk
    run_pair wall-04 wall android
    if ((restore_due)); then
        restore_frequency || fail 'GPU OPP restoration did not complete on the original boot'
    fi
    summarize wall wall- wall-summary.tsv
    summarize wall-batch batch- batch-summary.tsv
elif [[ $timing == wall-clvk-ab || $timing == profile-clvk-ab ]]; then
    batch_mode=wall-batch
    if [[ $timing == profile-clvk-ab ]]; then
        batch_mode=profile-batch
    fi
    options=("--$batch_mode" --clvk-ab)
    for pair in 01 02 03 04; do
        if [[ $pair == 01 || $pair == 04 ]]; then
            run baseline "$pair-baseline" 100 "$batch_mode"
            run candidate "$pair-candidate" 100 "$batch_mode"
        else
            run candidate "$pair-candidate" 100 "$batch_mode"
            run baseline "$pair-baseline" 100 "$batch_mode"
        fi
        options+=(--pair "$evidence/$pair-baseline.log" "$evidence/$pair-candidate.log")
    done
    python3 "$project/opencl/scripts/summarize-profile.py" "${options[@]}" | tee "$evidence/summary.tsv"
    if [[ $enqueue_trace == 1 ]]; then
        python3 "$project/opencl/scripts/summarize-enqueue-trace.py" \
            "$evidence/"*-candidate.log | tee "$evidence/enqueue-trace.tsv"
    fi
else
    run_pair 01 "$timing" android
    run_pair 02 "$timing" clvk
    run_pair 03 "$timing" android
    run_pair 04 "$timing" clvk
    summarize "$timing" '' summary.tsv
fi
