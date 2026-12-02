#!/usr/bin/env bash
#
# Build and optionally run the fixed compute timing probe.
#
# Modes:
#   build                 Build the shared SPIR-V, glibc probe and Android probe.
#   device-info           Read-only OPD2407 identity/control checks. No Vulkan.
#   arm|panvk             Refuse until a coordinator-assigned GPU slot exists.
#
# The measured A/B must run with a quiet device interval. This wrapper
# deliberately requires MMGA_GPU_SLOT_ACK=1 before any GPU process starts, and
# keeps all device-local files under a unique /data/local/tmp/mmga-perf-* path.
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
adb_serial=${ANDROID_SERIAL:-127.0.0.1:5555}
mode=${1:-build}
shift || true

die() { printf 'run-compute-perf: %s\n' "$*" >&2; exit 1; }

need_slot() {
    [[ ${MMGA_GPU_SLOT_ACK:-0} == 1 ]] ||
        die "GPU run refused: set MMGA_GPU_SLOT_ACK=1 only after the coordinator assigns a quiet slot"
}

device_info() {
    local out=$project/build/perf/device-info-$(date -u +%Y%m%dT%H%M%SZ).txt
    mkdir -p "$project/build/perf"
    {
        printf 'timestamp_utc=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        adb -s "$adb_serial" get-state
        adb -s "$adb_serial" shell '
            printf "model=%s\n" "$(getprop ro.product.model)"
            printf "device=%s\n" "$(getprop ro.product.device)"
            printf "fingerprint=%s\n" "$(getprop ro.build.fingerprint)"
            printf "soc=%s\n" "$(getprop ro.soc.model)"
            printf "android_release=%s\n" "$(getprop ro.build.version.release)"
            printf "vndk=%s\n" "$(getprop ro.vndk.version)"
            printf "selinux=%s\n" "$(getenforce)"
            printf "kernel=%s\n" "$(uname -r)"
            printf "mali_device=%s\n" "$(test -c /dev/mali0 && echo present || echo missing)"
            printf "dma_heap_system=%s\n" "$(test -c /dev/dma_heap/system && echo present || echo missing)"
            printf "cpu_online=%s\n" "$(cat /sys/devices/system/cpu/online)"
            printf "loadavg=%s\n" "$(cat /proc/loadavg)"
            printf "thermal_zones=%s\n" "$(find /sys/class/thermal -maxdepth 1 -name "thermal_zone*" | wc -l)"
            printf "thermal_max_c=%s\n" "$(for z in /sys/class/thermal/thermal_zone*; do cat "$z/temp" 2>/dev/null; done | sort -nr | head -1)"
            printf "cpufreq_cur=%s\n" "$(cat /sys/devices/system/cpu/cpu*/cpufreq/scaling_cur_freq 2>/dev/null | paste -sd, -)"
            printf "systemd_hostpid=%s\n" "$(pidof systemd | tr " " ",")"
            printf "droidspaces=%s\n" "$(pidof com.droidspaces.app)"
        '
    } | tee "$out"
    printf 'device-info: %s\n' "$out"
}

case $mode in
    build)
        JOBS=1 "$project/scripts/build-compute-perf.sh"
        ;;
    device-info)
        device_info
        ;;
    arm)
        need_slot
        "$project/scripts/run-arm-compute.sh"
        ;;
    panvk)
        need_slot
        "$project/scripts/run-panvk-compute.sh"
        ;;
    *)
        die "usage: $0 build|device-info|arm|panvk"
        ;;
esac
