#!/bin/bash
set -euo pipefail
out=$1 pid=$2 runtime=/opt/mmga-package-smoke
launcher=/data/local/tmp/mmga-opencl-hostpid
fault='GPU Fault 0x|GPU_SHAREABILITY_FAULT|CS_FATAL|CSF.*(fatal|bus fault|timeout)|KCPU.*(timeout|timed out)|FENCE_SIGNAL.*(timeout|timed out)|kernel BUG|Internal error'
adb -d shell dmesg > "$out/before.log"
adb -d shell 'cat /proc/uptime; dumpsys window | grep mCurrentFocus' > "$out/device-before.txt"
if ! awk -v pattern="$fault" '/^\[[[:space:]]*[0-9]/ {
    time=substr($0,2)+0
    if ($0 ~ pattern) lastfault=time
}
END {printf "kernel_time=%.6f last_gpu_fault=%.6f\n", time, lastfault; exit lastfault && time-lastfault < 30}' "$out/before.log" > "$out/preflight.txt"; then
    cat "$out/preflight.txt"; exit 1
fi
run_case() {
    local label=$1 command=$2 before result=0
    adb -d shell dmesg > "$out/$label-before.log"
    before=$(awk '/^\[[[:space:]]*[0-9]/ {t=substr($0,2)+0} END {printf "%.6f\n", t}' "$out/$label-before.log")
    printf '%s lower_kernel_timestamp=%s\n' "$label" "$before" >> "$out/preflight.txt"
    adb -d shell "$launcher --target-pid $pid --uid 62000 --gid 62000 --groups 786 --chdir $runtime/run -- /usr/bin/timeout -k 2s 25s /usr/bin/env -i PATH=/usr/bin:/bin HOME=/home/mmga XDG_RUNTIME_DIR=$runtime/run $command" > "$out/$label.log" 2>&1 || result=$?
    sleep 1
    adb -d shell dmesg > "$out/$label-after.log"
    awk -v start="$before" -v pattern="$fault" '/^\[[[:space:]]*[0-9]/ && substr($0,2)+0 > start && $0 ~ pattern' "$out/$label-after.log" > "$out/$label-new-faults.txt"
    cat "$out/$label.log" "$out/$label-new-faults.txt"
    [[ $result == 0 && ! -s $out/$label-new-faults.txt ]]
}
base="MESA_LOADER_DRIVER_OVERRIDE=zink GALLIUM_DRIVER=zink EGL_PLATFORM=surfaceless LIBGL_DRIVERS_PATH=/opt/mmga/mesa-26.3.0/dri MESA_LOADER_DRIVER_DIR=/opt/mmga/mesa-26.3.0/dri __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mmga_mesa.json VK_DRIVER_FILES=$runtime/panvk-full.json $runtime/zink-dmabuf"
test_case() {
    local label=$1 command=$2
    if run_case "$label" "$command"; then
        printf '%s pass\n' "$label"
    else
        printf '%s failed\n' "$label"
        [[ ! -s $out/$label-new-faults.txt ]] || exit 1
    fi
}
for try in 1 2; do
    test_case "uncached-full-baseline-$try" "$base /dev/dma_heap/mtk_mm-uncached 2800 2000 11200"
    test_case "uncached-full-clear-coherent-$try" "PANVK_KBASE_IMPORT_CLEAR=0x400 $base /dev/dma_heap/mtk_mm-uncached 2800 2000 11200"
    test_case "uncached-full-gpu-uncached-$try" "PANVK_KBASE_IMPORT_SET=0x200000 $base /dev/dma_heap/mtk_mm-uncached 2800 2000 11200"
done
adb -d shell 'cat /proc/uptime; dumpsys window | grep mCurrentFocus' > "$out/device-after.txt"
