#!/usr/bin/env bash
set -euo pipefail
umask 077
source "$(dirname -- "${BASH_SOURCE[0]}")/../../scripts/opd2407-fault-boot.sh"

die() { printf 'run-ab24-handoff: %s\n' "$*" >&2; exit 1; }
if [[ $# != 4 ]]; then
    printf 'usage: %s ANDROID_PROBE LINUX_IMPORTER CHART.h264 NEW_EVIDENCE_DIR\n' "$0" >&2
    exit 64
fi
producer=$1
consumer=$2
chart=$3
evidence=$4
serial=${ANDROID_SERIAL:?reserve the device and set ANDROID_SERIAL}
container=${MMGA_AB24_CONTAINER:?select an isolated Droidspaces candidate}
helper=${MMGA_AB24_HOSTPID_HELPER:?set the host-PID helper on Android}
expected=${MMGA_AB24_PANVK_SHA256:?pin the stock or diagnostic PanVK DSO}
variant=${MMGA_AB24_MODIFIER:-linear}
frames=${MMGA_AB24_FRAMES:-5}
gpu_sync=${MMGA_AB24_GPU_SYNC:-0}
cpu_acquire=${MMGA_AB24_CPU_ACQUIRE:-0}
cpu_release=${MMGA_AB24_CPU_RELEASE:-0}
force_flush=${PANVK_KBASE_FORCE_WAIT_CACHE_FLUSH:-0}
override=${MMGA_AB24_PANVK_DSO:-}
faults='CS_FATAL|CS_BUS_FAULT|GPU_SHAREABILITY_FAULT|fatal.*CSF|CSF.*(bus fault|fault|timeout)|KCPU.*(timeout|timed out)|FENCE_(SIGNAL|WAIT).*(timeout|timed out)|kernel BUG|Internal error'

[[ $container =~ ^[a-zA-Z0-9_.-]+$ && $container != . && $container != .. ]] ||
    die 'invalid Droidspaces container name'
[[ $helper =~ ^/data/local/tmp/[a-zA-Z0-9_.-]+$ && $expected =~ ^[a-f0-9]{64}$ ]] ||
    die 'invalid helper path or driver hash'
[[ $variant == linear || $variant == afbc ]] || die 'invalid modifier'
[[ $frames == 1 || $frames == 5 ]] || die 'expected one or five frames'
for value in "$gpu_sync" "$cpu_acquire" "$cpu_release" "$force_flush"; do
    [[ $value == 0 || $value == 1 ]] || die 'boolean settings must be 0 or 1'
done
[[ -f $producer && -f $consumer && -s $chart ]] || die 'missing probe or chart'
[[ -z $override || -f $override ]] || die 'missing diagnostic PanVK DSO'
[[ $force_flush == 0 || -n $override ]] || die 'cache-flush override requires a diagnostic DSO'
mkdir -- "$evidence" || die 'evidence directory must be new'

device=(adb -s "$serial")
remote() { "${device[@]}" shell -n "$@"; }
[[ $("${device[@]}" get-state) == device && $(remote id -u) == 0 ]] ||
    die 'ADB root shell unavailable'
boot_id=$(remote cat /proc/sys/kernel/random/boot_id | tr -d '\r') || die 'could not read Android boot'
mmga_require_gpu_boot "$boot_id" || exit 1
printf '%s\n' "$boot_id" > "$evidence/boot-id.txt"
pid=$(remote "cat /data/local/Droidspaces/Pids/$container.pid" | tr -d '\r\n')
[[ $pid =~ ^[1-9][0-9]+$ ]] || die 'invalid container init host PID'
root=/proc/$pid/root
[[ $(remote "awk '/^NSpid:/{print \$NF}' /proc/$pid/status") == 1 ]] ||
    die 'target is not a PID namespace init'
remote "test -x $helper && test -c $root/dev/mali0 && test -r $root/etc/mmga/graphics.env" ||
    die 'host-PID, Mali or graphics environment unavailable'

capture() {
    [[ $(remote cat /proc/sys/kernel/random/boot_id | tr -d '\r') == "$boot_id" ]] || return 1
    remote dmesg > "$evidence/kernel-$1.log" || return 1
    [[ -s $evidence/kernel-$1.log ]] || return 1
    rg -i "$faults" "$evidence/kernel-$1.log" > "$evidence/faults-$1.txt" || [[ $? == 1 ]]
}
capture before && [[ ! -s $evidence/faults-before.txt ]] || die 'kernel preflight failed'

android_dir=$(remote 'mktemp -d /data/local/tmp/mmga-ab24.XXXXXXXX')
[[ $android_dir =~ ^/data/local/tmp/mmga-ab24\.[a-zA-Z0-9]{8}$ ]] ||
    die 'invalid Android staging path'
linux_dir=
follow=
stop_apps() {
    remote "for pfile in $android_dir/probe.pid ${linux_dir:+$root$linux_dir/import.pid}; do
        test -r \$pfile || continue
        read p < \$pfile || continue
        case \$p in ''|*[!0-9]*) continue;; esac
        case \$(readlink /proc/\$p/exe) in
            $android_dir/probe|${linux_dir:-/not-created}/import|$root${linux_dir:-/not-created}/import)
                kill -TERM \$p 2>/dev/null;;
        esac
    done; true" >/dev/null 2>&1 || true
}
cleanup() {
    stop_apps
    if [[ -n $follow ]]; then
        kill "$follow" 2>/dev/null || true
        wait "$follow" 2>/dev/null || true
    fi
    remote "rm -f $android_dir/{probe,probe.pid,chart.h264}; rmdir $android_dir" >/dev/null 2>&1 || true
    if [[ -n $linux_dir ]]; then
        remote "rm -f $root$linux_dir/{s,import,import.pid,panvk.so,icd.json}; rmdir $root$linux_dir" \
            >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

staging=$(remote "mktemp -d $root/tmp/mmga-ab24.XXXXXXXX")
linux_dir=${staging#"$root"}
if [[ ! $linux_dir =~ ^/tmp/mmga-ab24\.[a-zA-Z0-9]{8}$ ]]; then
    linux_dir=
    die 'invalid Linux staging path'
fi
"${device[@]}" push "$producer" "$android_dir/probe"
"${device[@]}" push "$chart" "$android_dir/chart.h264"
"${device[@]}" shell -T "cat >$root$linux_dir/import" < "$consumer"
remote "chmod 0755 $android_dir/probe $root$linux_dir/import; chown 62000:62000 $root$linux_dir"
sha256sum -- "$producer" "$chart" "$consumer" > "$evidence/inputs-host.sha256"
remote "sha256sum $android_dir/probe $android_dir/chart.h264 $root$linux_dir/import" > "$evidence/inputs-device.sha256"
diff -u <(awk '{print $1}' "$evidence/inputs-host.sha256") \
        <(awk '{print $1}' "$evidence/inputs-device.sha256") || die 'device input hashes differ'

driver=$root/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so
icd=/usr/share/vulkan/icd.d/mmga-panvk.json
if [[ -n $override ]]; then
    driver=$root$linux_dir/panvk.so
    icd=$linux_dir/icd.json
    "${device[@]}" shell -T "cat >$driver" < "$override"
    printf '{"file_format_version":"1.0.0","ICD":{"library_path":"%s/panvk.so","api_version":"1.4.0"}}\n' "$linux_dir" |
        "${device[@]}" shell -T "cat >$root$icd"
    remote "chmod 0644 $driver $root$icd"
fi
remote "sha256sum $driver" > "$evidence/panvk.sha256"
[[ $(awk '{print $1}' "$evidence/panvk.sha256") == "$expected" ]] || die 'driver hash differs'

remote 'exec timeout -k 1s 40s dmesg -W' > "$evidence/kernel-live.log" 2> "$evidence/kernel-live.stderr" &
follow=$!
sleep 0.2
kill -0 "$follow" || die 'kernel follow unavailable'
capture ready && [[ ! -s $evidence/faults-ready.txt ]] || die 'kernel fault before workload'
{
    printf 'start_utc=%s\nvariant=%s\ncontainer=%s\ninit_host_pid=%s\n' "$(date -u +%FT%TZ)" "$variant" "$container" "$pid"
    printf 'frames=%s\ngpu_sync=%s\ncpu_acquire=%s\ncpu_release=%s\nforce_flush=%s\n' \
        "$frames" "$gpu_sync" "$cpu_acquire" "$cpu_release" "$force_flush"
} > "$evidence/result.txt"

remote "$helper --target-pid $pid --uid 62000 --gid 62000 --groups 786 --chdir $linux_dir -- \
    /usr/bin/timeout -k 2s 27s /usr/bin/env -i PATH=/usr/bin:/bin HOME=$linux_dir XDG_RUNTIME_DIR=$linux_dir \
    MESA_SHADER_CACHE_DISABLE=1 MMGA_AB24_GPU_SYNC=$gpu_sync MMGA_AB24_CPU_ACQUIRE=$cpu_acquire \
    PANVK_KBASE_FORCE_WAIT_CACHE_FLUSH=$force_flush VK_LOADER_LAYERS_DISABLE=~implicit~ /bin/sh -c \
    'set -a; . /etc/mmga/graphics.env; set +a;
        export EGL_PLATFORM=surfaceless GALLIUM_DRIVER=zink VK_DRIVER_FILES=$icd;
        echo \$\$ > import.pid; exec ./import --listen $linux_dir/s $frames'" > "$evidence/linux.log" 2>&1 &
linux_job=$!
for attempt in {1..30}; do
    remote "test -S $root$linux_dir/s" && break
    kill -0 "$linux_job" 2>/dev/null || break
    sleep 0.08
done
android_status=125
linux_status=0
guard_status=0
if remote "test -S $root$linux_dir/s"; then
    kill -0 "$follow" && ! rg -iq "$faults" "$evidence/kernel-live.log" ||
        die 'kernel guard stopped before producer launch'
    remote "timeout -k 2s 30s /system/bin/sh -c 'echo \$\$ >$android_dir/probe.pid;
        exec env MMGA_AB24_SOCKET=$root$linux_dir/s MMGA_AB24_FRAMES=$frames MMGA_AB24_MODIFIER=$variant \
        MMGA_AB24_GPU_SYNC=$gpu_sync MMGA_AB24_CPU_RELEASE=$cpu_release \
        $android_dir/probe $android_dir/chart.h264 c2.mtk.avc.decoder private'" > "$evidence/android.log" 2>&1 &
    android_job=$!
    while kill -0 "$linux_job" 2>/dev/null || kill -0 "$android_job" 2>/dev/null; do
        if ! kill -0 "$follow" 2>/dev/null || rg -iq "$faults" "$evidence/kernel-live.log"; then
            guard_status=1
            stop_apps
            break
        fi
        sleep 0.1
    done
    android_status=0
    wait "$android_job" || android_status=$?
fi
wait "$linux_job" || linux_status=$?
printf 'end_utc=%s\nandroid_exit=%d\nlinux_exit=%d\nguard_exit=%d\n' \
    "$(date -u +%FT%TZ)" "$android_status" "$linux_status" "$guard_status" >> "$evidence/result.txt"
sleep 1
capture after || die 'kernel postflight unavailable'
rg -i "$faults" "$evidence/kernel-live.log" > "$evidence/faults-live.txt" || [[ $? == 1 ]]
[[ $guard_status == 0 && ! -s $evidence/faults-live.txt && ! -s $evidence/faults-after.txt ]] ||
    die 'workload interrupted or kernel fault matched; stop further GPU tests'
[[ $android_status:$linux_status == 0:0 ]] || die "probe failed: Android $android_status, Linux $linux_status"
rg -x "AB24_HANDOFF_RESULT=PASS frames=$frames/$frames" "$evidence/android.log"
rg '^RESULT PASS mode=private images=5 pts=5/5 ' "$evidence/android.log"
rg -x "AB24_IMPORT reuse=$frames imports=1" "$evidence/linux.log"
rg -x 'AB24_IMPORT_RESULT=PASS' "$evidence/linux.log"
awk -v expected="$((frames * 4))" '/^AB24_IMPORT frame=/ {seen++}
    END {exit !(seen == expected)}' "$evidence/linux.log" || die 'incorrect number of decoded samples'
