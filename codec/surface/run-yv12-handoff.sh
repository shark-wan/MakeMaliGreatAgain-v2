#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$here/../../scripts/opd2407-fault-boot.sh"

die() { printf 'run-yv12-handoff: %s\n' "$*" >&2; exit 1; }
if [[ $# != 6 ]]; then
    printf 'usage: %s PROBE.jar PROBE.so MAPPER_WORKER IMPORTER CHART.mp4 NEW_EVIDENCE_DIR\n' "$0" >&2
    exit 64
fi
serial=${ANDROID_SERIAL:?select the reserved device}
boot=${MMGA_BLOCK_BOOT_ID:?pin the reserved boot}
container=${MMGA_YV12_CONTAINER:?select the isolated Debian container}
helper=${MMGA_YV12_HOSTPID_HELPER:?set the host PID helper path}
expected=${MMGA_YV12_PANVK_SHA256:?pin the installed PanVK DSO}
frames=${MMGA_YV12_FRAMES:-5}
retire_before_reply=${MMGA_YV12_RETIRE_BEFORE_REPLY:-0}
prime2=${MMGA_YV12_PRIME2:-0}
probe_backpressure=${MMGA_YV12_PROBE_BACKPRESSURE:-0}
fixture_crop=${MMGA_YV12_FIXTURE_RIGHT_CROP:-0}
va_lib=${MMGA_YV12_VA_LIBDIR:-/usr/lib/aarch64-linux-gnu/mmga-vaapi}
consumer=$4
out=$6
device=(adb -s "$serial")
faults='CS_FATAL|CS_BUS_FAULT|GPU_SHAREABILITY_FAULT|fatal.*CSF|CSF.*(bus fault|fault|timeout)|KCPU.*(timeout|timed out)|FENCE_(SIGNAL|WAIT).*(timeout|timed out)|kernel BUG|Internal error'
remote() { timeout -k 1s 12s "${device[@]}" shell -n "$@"; }
actual_boot() { remote 'cat /proc/sys/kernel/random/boot_id'; }
same_boot() { [[ $(actual_boot) == "$boot" ]]; }

[[ $container =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ &&
   $helper =~ ^/data/local/tmp/([A-Za-z0-9_][A-Za-z0-9_.-]*/)*[A-Za-z0-9_][A-Za-z0-9_.-]*$ &&
   $expected =~ ^[a-f0-9]{64}$ ]] ||
    die 'invalid container, helper path or driver hash'
[[ $frames =~ ^([1-9]|[12][0-9]|30)$ ]] || die 'expected 1 to 30 YV12 frames'
importer_args=''
case $retire_before_reply in
    0) ;;
    1) importer_args=' --retire-before-reply' ;;
    *) die 'retire before reply must be 0 or 1' ;;
esac
va_env=''
case $prime2 in
    0) ;;
    1)
        [[ $va_lib =~ ^/([A-Za-z0-9_-][A-Za-z0-9_.-]*/)*[A-Za-z0-9_-][A-Za-z0-9_.-]*$ ]] ||
            die 'invalid VA runtime path'
        va_env="LIBVA_DRIVER_NAME=termuxva LIBVA_DRIVERS_PATH=$va_lib/dri TERMUX_VA_BRIDGE=1 \
TERMUX_VA_GPU_BACKEND=sw LD_PRELOAD=$va_lib/libtva_drm_shim_wayland.so"
        importer_args+=' --prime2'
        ;;
    *) die 'PRIME2 mode must be 0 or 1' ;;
esac
case $probe_backpressure in
    0) ;;
    1)
        [[ $prime2 == 1 && $frames -gt 1 ]] || die 'backpressure probe requires PRIME2 and multiple frames'
        importer_args+=' --probe-backpressure'
        ;;
    *) die 'backpressure probe must be 0 or 1' ;;
esac
visible_width=128
case $fixture_crop in
    0) ;;
    1)
        [[ $prime2 == 1 && $frames == 30 ]] || die 'right-crop fixture requires 30 frames and PRIME2'
        importer_args+=' --fixture-right-crop'
        visible_width=126
        ;;
    *) die 'right-crop fixture mode must be 0 or 1' ;;
esac
for input in "$1" "$2" "$3" "$consumer" "$5"; do
    [[ -f $input && -s $input ]] || die 'missing input'
done
mmga_require_gpu_boot "$boot" && same_boot || die 'invalid or unexpected boot'
[[ $(remote id -u) == 0 && $(remote getprop ro.product.model) == OPD2407 ]] ||
    die 'ADB root on OPD2407 is required'
pid=$(remote "cat /data/local/Droidspaces/Pids/$container.pid")
main_pid=$(remote 'cat /data/local/Droidspaces/Pids/Debian.pid')
[[ $container != Debian && $pid =~ ^[1-9][0-9]*$ && $pid != "$main_pid" ]] ||
    die 'select the isolated Debian container'
root=/proc/$pid/root
container_state() {
    same_boot &&
        [[ $(remote "awk '/^NSpid:/{print \$NF}' /proc/$pid/status") == 1 ]] &&
        [[ $(remote "cat /data/local/Droidspaces/Pids/$container.pid") == "$pid" ]]
}
container_state &&
    remote "test -x $helper && test -c $root/dev/mali0 && test -r $root/etc/mmga/graphics.env" ||
    die 'container or graphics environment unavailable'
mkdir -- "$out" || die 'evidence directory must be new'
printf 'boot_id=%s\ncontainer=%s\ninit_host_pid=%s\nretire_before_reply=%s\nprime2=%s\nprobe_backpressure=%s\nfixture_right_crop=%s\n' \
    "$boot" "$container" "$pid" "$retire_before_reply" "$prime2" "$probe_backpressure" "$fixture_crop" > "$out/result.txt"
if [[ $prime2 == 1 ]]; then
    remote "cd $root$va_lib && sha256sum dri/termuxva_drv_video.so libtva_drm_shim_wayland.so" \
        > "$out/va-runtime.sha256" || die 'VA runtime unavailable'
fi
driver=$root/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so
remote "sha256sum $driver" > "$out/panvk.sha256"
[[ $(awk '{print $1}' "$out/panvk.sha256") == "$expected" ]] || die 'PanVK hash changed'

directory=$(remote "mktemp -d $root/tmp/mmga-yv12.XXXXXXXX")
path=${directory#"$root"}
[[ $path =~ ^/tmp/mmga-yv12\.[[:alnum:]]{8}$ ]] || die 'invalid Linux staging path'
jobs=()
cleanup() {
    local status=$?
    trap - EXIT
    if ((status != 0)) && container_state; then
        remote "if read -r importer < $directory/pid; then
            case \$importer in ''|0|*[!0-9]*) exit 1 ;; esac
            if tr '\\000' '\\n' 2>/dev/null < /proc/\$importer/cmdline | grep -Fqx $path/socket; then
                kill -TERM \$importer
            fi
        fi" || :
    fi
    for job in "${jobs[@]}"; do
        if kill -0 "$job" 2>/dev/null; then
            kill -TERM "$job" 2>/dev/null || :
            wait "$job" 2>/dev/null || :
        fi
    done
    if container_state &&
       remote "cd $directory && rm -f -- import socket pid && cd .. && rmdir -- $directory"; then
        printf 'linux_staging_cleanup=pass\n' >> "$out/result.txt"
    else
        printf 'linux_staging_cleanup=fail path=%s\n' "$directory" >> "$out/result.txt"
        status=1
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

timeout -k 1s 12s "${device[@]}" shell -T "cat >$directory/import" < "$consumer"
remote "chmod 0755 $directory/import && chown 62000:62000 $directory"
printf '%s  import-yv12\n' "$(sha256sum -- "$consumer" | awk '{print $1}')" > "$out/importer-host.sha256"
remote "sha256sum $directory/import" > "$out/importer-device.sha256"
diff -u <(awk '{print $1}' "$out/importer-host.sha256") <(awk '{print $1}' "$out/importer-device.sha256")

remote dmesg > "$out/kernel-before.log"
[[ -s $out/kernel-before.log ]] && ! rg -iq "$faults" "$out/kernel-before.log" ||
    die 'kernel preflight failed'
timeout -k 1s 43s "${device[@]}" shell -n 'exec timeout -k 1s 40s dmesg -W' \
    > "$out/kernel-live.log" 2> "$out/kernel-live.stderr" &
follow=$!
jobs+=("$follow")
timeout -k 1s 34s "${device[@]}" shell -n "$helper --target-pid $pid --uid 62000 --gid 62000 \
    --groups 786 --chdir $path -- /usr/bin/timeout -k 1s 30s /usr/bin/env -i \
    PATH=/usr/bin:/bin HOME=$path XDG_RUNTIME_DIR=$path MESA_SHADER_CACHE_DISABLE=1 \
    VK_LOADER_LAYERS_DISABLE=~implicit~ /bin/sh -c 'set -a; . /etc/mmga/graphics.env; set +a;
    export EGL_PLATFORM=surfaceless GALLIUM_DRIVER=zink VK_DRIVER_FILES=/usr/share/vulkan/icd.d/mmga-panvk.json;
    printf \"%s\\n\" \$\$ > pid;
    exec env $va_env ./import $path/socket $frames$importer_args'" > "$out/linux.log" 2>&1 &
linux=$!
jobs+=("$linux")
for attempt in {1..30}; do
    remote "test -S $directory/socket" && break
    kill -0 "$linux" 2>/dev/null || die 'Linux importer exited before binding its socket'
    sleep 0.1
done
remote "test -S $directory/socket" && kill -0 "$follow" && container_state &&
    ! rg -iq "$faults" "$out/kernel-live.log" || die 'preflight failed before MediaCodec launch'

MMGA_BLOCK_YUV_REFERENCE= MMGA_BLOCK_COLOR=0 MMGA_BLOCK_FRAMES="$frames" MMGA_BLOCK_YV12_SOCKET="$directory/socket" \
    MMGA_BLOCK_YV12_REQUIRE_FULL_CROP="$prime2" \
    MMGA_BLOCK_YV12_FIXTURE_RIGHT_CROP="$fixture_crop" \
    "$here/run-block-model-probe.sh" "$1" "$2" "$3" "$5" "$out/android" > "$out/android.log" 2>&1 &
android=$!
jobs+=("$android")
while kill -0 "$android" 2>/dev/null || kill -0 "$linux" 2>/dev/null; do
    if ! kill -0 "$follow" 2>/dev/null || rg -iq "$faults" "$out/kernel-live.log"; then
        printf 'kernel_live_guard=fail\n' >> "$out/result.txt"
        die 'live kernel guard stopped the test'
    fi
    sleep 0.1
done
android_status=0
linux_status=0
wait "$android" || android_status=$?
wait "$linux" || linux_status=$?
printf 'android_exit=%s\nlinux_exit=%s\n' "$android_status" "$linux_status" >> "$out/result.txt"
container_state && remote dmesg > "$out/kernel-after.log" && [[ -s $out/kernel-after.log ]] &&
    ! rg -iq "$faults" "$out/kernel-after.log" && ! rg -iq "$faults" "$out/kernel-live.log" ||
    die 'kernel or container postflight failed'
[[ $android_status:$linux_status == 0:0 ]] || die 'Android or Linux probe failed'
rg -qx 'BLOCK_MODEL_DEVICE_RESULT=PASS' "$out/android/result.txt"
rg -qx "YV12_IMPORT_RESULT=PASS frames=$frames samples=$((frames * 4))" "$out/linux.log"
if [[ $probe_backpressure == 1 ]]; then
    awk '
        /^YV12_IMPORT backpressure frame=1 quiet_ms=150$/ { gated = 1 }
        /^YV12_IMPORT release frame=1 / { exit !gated }
    ' "$out/linux.log" || die 'release reply preceded the backpressure check'
    rg -qx 'YV12_IMPORT backpressure frame=1 quiet_ms=150' "$out/linux.log"
fi
if [[ $retire_before_reply == 1 ]]; then
    awk -F 'frame=' '
        /^YV12_IMPORT views_retired frame=/ { retired = $2 }
        /^YV12_IMPORT release frame=/ {
            split($2, fields, " ")
            if (++released != retired || fields[1] != retired) exit 1
        }
        END { if (released != expected) exit 1 }
    ' expected="$frames" "$out/linux.log" || die 'view retirement did not precede each release reply'
fi
for ((frame = 1; frame <= frames; frame++)); do
    rg -qx "buffer frame=$frame release_sync_file status=[01] fences=[1-9][0-9]* signaled=true" \
        "$out/android/probe.log"
    if [[ $prime2 == 1 ]]; then
        rg -qx "crop frame=$frame size=${visible_width}x128 rect=0,0,$((visible_width - 1)),127" "$out/android/probe.log"
        rg -qx "YV12_PRIME2 frame=$frame dev=[0-9]+ ino=[1-9][0-9]* size=[1-9][0-9]* offsets=[0-9,]+ pitches=[0-9,]+ extent=${visible_width}x128" \
            "$out/linux.log"
    fi
    if [[ $fixture_crop == 1 ]]; then
        rg -qx "buffer frame=$frame physical=128x128 visible=126x128 origin=0,0 gralloc_crop=(compatible|unsupported)" \
            "$out/android/probe.log"
    fi
done
if [[ $prime2 == 1 ]]; then
    awk -v expected="$frames" '
        /^buffer frame=[0-9]+ release_sync_file .* signaled=true$/ {
            split($2, frame, "=")
            if (frame[2] != ++signaled || signaled != released + 1) exit 1
        }
        /^slot_released frame=/ {
            split($2, frame, "=")
            if (frame[2] != ++released || released != signaled) exit 1
        }
        END { if (released != expected || signaled != expected) exit 1 }
    ' "$out/android/probe.log" || die 'slot release ordering did not match release fences'
fi
printf 'YV12_HANDOFF_RESULT=PASS\n' | tee -a "$out/result.txt"
