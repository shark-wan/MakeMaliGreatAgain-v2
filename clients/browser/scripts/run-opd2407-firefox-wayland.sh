#!/usr/bin/env bash
# Use a live MMGA Plasma session on an already running Droidspaces container.
set -euo pipefail

usage() {
    printf 'Usage: %s ADB_SERIAL EXPECTED_BOOT_ID CONTAINER XDG_RUNTIME_DIR ANDROID_HOSTPID_EXEC GUEST_FIREFOX NEW_OUTPUT_DIR\n' "$0" >&2
    printf '  [--https-url URL] [--codec-daemon ANDROID_ARM64_BIN --fixture AVC_MP4 [--expected-frames N] [--queue-depth 1|2]\n' >&2
    printf '     [--vaapi-lib-dir GUEST_LIB_DIR] [--daemon-verbose] [--vaapi-timing] [--diagnose-dmabuf]\n' >&2
    printf '     [--seek-to SECONDS ...]]\n' >&2
    printf '  With seeks, --expected-frames is the exact frame count from the final seek keyframe to EOS.\n' >&2
    exit 2
}

[[ $# -ge 7 ]] || usage
serial=$1 boot=$2 container=$3 runtime=$4 hostpid=$5 firefox=$6 out=$7
shift 7
https=https://www.debian.org/
codec= fixture= frames=300 depth=1 vaapi_lib_dir= daemon_verbose=0 vaapi_timing=0 diagnose_dmabuf=0
seeks=()
while (( $# )); do
    case $1 in
        --daemon-verbose) daemon_verbose=1; shift; continue ;;
        --vaapi-timing) vaapi_timing=1; shift; continue ;;
        --diagnose-dmabuf) diagnose_dmabuf=1; shift; continue ;;
    esac
    [[ $# -ge 2 ]] || usage
    case $1 in
        --https-url) https=$2 ;;
        --codec-daemon) codec=$2 ;;
        --fixture) fixture=$2 ;;
        --expected-frames) frames=$2 ;;
        --queue-depth) depth=$2 ;;
        --seek-to)
            [[ $2 =~ ^[0-9]+([.][0-9]+)?$ && $2 =~ [1-9] ]] || usage
            seeks+=("$2") ;;
        --vaapi-lib-dir)
            [[ $2 =~ ^/opt/mmga(/[[:alnum:]_+-][[:alnum:].+_-]*)+$ ]] || usage
            vaapi_lib_dir=$2
            ;;
        *) usage ;;
    esac
    shift 2
done
[[ -n $serial && $boot =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] || usage
[[ $container =~ ^[[:alnum:]][[:alnum:]_-]*$ && $runtime =~ ^/tmp/mmga-anland[.][[:alnum:]_-]+$ ]] || usage
[[ $hostpid == "/data/local/tmp/${runtime##*/}/mmga-hostpid-exec" ]] || usage
[[ $firefox =~ ^/[a-zA-Z0-9._/+~-]+$ && $firefox != */../* && $firefox != */.. ]] || usage
url_pattern='^https://[][A-Za-z0-9._:%/-]+$'
[[ $https =~ $url_pattern && $frames =~ ^[1-9][0-9]*$ && $depth =~ ^[12]$ ]] || usage
[[ ( -z $codec && -z $fixture ) || ( -f $codec && -f $fixture ) ]] || usage
[[ -n $codec || ( -z $vaapi_lib_dir && $daemon_verbose == 0 && $vaapi_timing == 0 && $diagnose_dmabuf == 0 && ${#seeks[@]} == 0 ) ]] || usage
if (( ${#seeks[@]} )); then
    command -v ffprobe >/dev/null || { printf 'ffprobe is required to verify seek frame timestamps.\n' >&2; exit 2; }
    vaapi_timing=1
fi

scripts=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
project=$(cd -- "$scripts/../../.." && pwd -P)
source "$project/scripts/opd2407-fault-boot.sh"
mmga_require_gpu_boot "$boot"
mkdir -- "$out"
local_stage=$(mktemp -d)
remote_stage=
client=
adb=(adb -s "$serial")
cli=/data/local/Droidspaces/bin/droidspaces

device() {
    timeout -k 2s 10s "${adb[@]}" shell -T \
        "test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot' || exit 65
        $1"
}

cleanup() {
    local status=$?
    trap - EXIT
    trap '' HUP INT TERM
    if [[ -n $client ]]; then
        kill "$client" 2>/dev/null || :
        wait "$client" 2>/dev/null || :
    fi
    if [[ $remote_stage =~ ^/data/local/tmp/mmga-browser[.][[:alnum:]_-]{8}$ ]]; then
        device "if test -s '$remote_stage/runner.pid'; then
            read p < '$remote_stage/runner.pid'
            case \$p in ''|*[!0-9]*) exit 2;; esac
            if test \"\$p\" -gt 1 && test -d /proc/\$p &&
                tr '\\000' '\\n' </proc/\$p/cmdline | grep -Fxq '$remote_stage/runner.sh'; then
                kill -TERM \"\$p\" || exit 2
                for i in 1 2 3 4 5 6; do
                    test ! -e '$remote_stage/runner.pid' && break
                    sleep 1
                done
            fi
            test ! -e '$remote_stage/runner.pid' || exit 2
        fi
        rm -rf -- '$remote_stage'" >>"$out/cleanup.log" 2>&1 || status=1
    fi
    mmga_finish_gpu_guard || status=1
    rm -rf -- "$local_stage"
    printf '%s\n' "$status" >"$out/exit-code.txt"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

cat >"$local_stage/runner.sh" <<'ANDROID'
#!/system/bin/sh
set -eu
umask 077
remote=$1
container=$2
runtime=$3
hostpid=$4
firefox=$5
https=$6
depth=$7
target=$8
diagnose_dmabuf=$9
vaapi_lib_dir=${10}
daemon_verbose=${11}
vaapi_timing=${12}
shift 12
seek_args=
for seek do seek_args="$seek_args --seek-to $seek"; done
cli=/data/local/Droidspaces/bin/droidspaces
guest=/proc/$target/root
supervisor=${hostpid%/*}/mmga-session-supervisor
session=/run/mmga-vaapi
mkdir "$remote/evidence"
printf '%s\n' "$$" >"$remote/runner.pid"
profile=
guest_probe=
codec_pid=
created_socket_dir=0

child_running() {
    [ -n "$1" ] && [ "$(awk '$1 == "PPid:" { print $2 }' /proc/"$1"/status 2>/dev/null)" = "$$" ]
}

stop_child() {
    if child_running "$1"; then
        kill -TERM "$1" 2>/dev/null || :
        for delay in 1 2 3 4 5; do
            child_running "$1" || break
            sleep 1
        done
        if child_running "$1"; then kill -KILL "$1" 2>/dev/null || :; fi
    fi
    wait "$1"
}

cleanup() {
    status=$?
    trap - EXIT
    trap '' HUP INT TERM
    if [ -n "$guest_probe" ]; then stop_child "$guest_probe" || :; fi
    if [ -n "$codec_pid" ]; then stop_child "$codec_pid" || status=1; fi
    if [ "$created_socket_dir" = 1 ] && [ "$("$cli" --name="$container" pid)" = "$target" ]; then
        rm -f -- "$guest$session/termux-va.sock" "$guest$session/termux-va.sock.lock" || status=1
        rmdir -- "$guest$session" || status=1
    fi
    if [ -n "$profile" ] && [ "$("$cli" --name="$container" pid)" = "$target" ]; then
        rm -rf -- "$profile" || status=1
    fi
    rm -f -- "$remote/runner.pid"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

test "$("$cli" --name="$container" pid)" = "$target"
test -S "$guest$runtime/wayland-0"
test -x "$guest$firefox"
test -x "$hostpid" && test -x "$supervisor"
uid=$(stat -c %u "$guest$runtime")
gid=$(stat -c %g "$guest$runtime")
test "$uid" = "$("$cli" --name="$container" run /usr/bin/id -u mmga)"
test "$gid" = "$("$cli" --name="$container" run /usr/bin/id -g mmga)"
test "$uid" != 0 && test "$gid" != 0
groups=$("$cli" --name="$container" run /usr/bin/id -G mmga | tr ' ' ',')
if [ "$(stat -c %g "$guest/dev/dri/card0")" = 1000 ]; then groups=$groups,1000; fi
profile=$(mktemp -d "$guest$runtime/mmga-browser.XXXXXXXX")
app=$runtime/${profile##*/}
mkdir "$profile/media"
cp "$remote/"*.py "$profile/"
if [ -f "$remote/avc.mp4" ]; then cp "$remote/avc.mp4" "$profile/"; fi
chown -R "$uid:$gid" "$profile"
sha256sum "$guest$firefox" | cut -d ' ' -f 1 >"$remote/evidence/firefox-binary.sha256"
graphics_libs=${firefox%/*}:/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu:/opt/mmga/wayland-1.26.0/lib

run_guest() {
    limit=$1
    shift
    "$supervisor" "$hostpid" --target-pid "$target" --container-net --vaapi-devices \
        --uid "$uid" --gid "$gid" --groups "$groups" --chdir "$app" -- \
        /usr/bin/env -i HOME=/home/mmga PATH=/usr/bin:/bin LC_ALL=C.UTF-8 \
        XDG_RUNTIME_DIR="$runtime" WAYLAND_DISPLAY=wayland-0 XDG_SESSION_TYPE=wayland \
        LD_LIBRARY_PATH="$graphics_libs" \
        GALLIUM_DRIVER=zink GBM_BACKEND=dri GBM_BACKENDS_PATH=/opt/mmga/mesa-26.3.0/gbm \
        LIBGL_DRIVERS_PATH=/opt/mmga/mesa-26.3.0/dri MESA_LOADER_DRIVER_OVERRIDE=zink \
        VK_DRIVER_FILES=/usr/share/vulkan/icd.d/mmga-panvk.json \
        __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mmga_mesa.json \
        MMGA_EGL_WAYLAND_KOPPER=1 PANVK_KBASE_DRI3=1 MOZ_MMGA_RDD_SOFTWARE_EGL=1 \
        TERMUX_VA_SHM_ON_CONTROL=1 DMD_VA_CONTIGUOUS_DMABUF=1 MOZ_DRM_DEVICE=/dev/mali0 \
        /usr/bin/timeout -k 2s "$limit" "$@" &
    guest_probe=$!
    status=0
    wait "$guest_probe" || status=$?
    guest_probe=
    return "$status"
}

result=0
run_guest 42s /usr/bin/python3 "$app/verify-firefox-wayland-https.py" "$firefox" "$https" "$app/https.json" \
    >/dev/null 2>&1 || result=1
cp "$profile/https.json" "$remote/evidence/" || result=1

if [ -f "$remote/avc.mp4" ]; then
    if [ -n "$vaapi_lib_dir" ]; then
        run_guest 5s /bin/sh -ec '
            test "$(readlink -f -- "$1")" = "$1"
            test "$(readlink -f -- "$1/dri/termuxva_drv_video.so")" = "$1/dri/libgallium_drv_video.so"
            test "$(readlink -f -- "$1/libtva_drm_shim_wayland.so")" = "$1/libtva_drm_shim_wayland.so"
            sha256sum "$1/dri/termuxva_drv_video.so" "$1/libtva_drm_shim_wayland.so"
        ' sh "$vaapi_lib_dir" >"$remote/evidence/vaapi-runtime.sha256"
    fi
    if [ "$diagnose_dmabuf" = 1 ]; then
        probe_status=0
        run_guest 5s /usr/bin/python3 "$app/probe-dma-heap.py" \
            >"$remote/evidence/dma-heap.log" 2>&1 || probe_status=$?
        printf 'exit_status=%s\n' "$probe_status" >>"$remote/evidence/dma-heap.log"
    fi
    # Firefox's exact-path RDD broker uses a filesystem socket. Reserve it for
    # this run so its codec log and frame counts belong to this browser only.
    mkdir -m 0750 "$guest$session"
    created_socket_dir=1
    chown "0:$gid" "$guest$session"
    chmod 0700 "$remote/termux-va"
    set -- "$remote/termux-va" --sock "$guest$session" -t
    if [ "$daemon_verbose" = 1 ]; then set -- "$@" -v; fi
    "$@" >"$remote/evidence/codec.log" 2>&1 &
    codec_pid=$!
    for delay in 1 2 3 4 5; do
        [ -S "$guest$session/termux-va.sock" ] && break
        child_running "$codec_pid" || exit 1
        sleep 1
    done
    test -S "$guest$session/termux-va.sock"
    chown "0:$gid" "$guest$session/termux-va.sock"
    chmod 0660 "$guest$session/termux-va.sock"
    set -- /usr/bin/mmga-vaapi "$session/termux-va.sock"
    if [ "$diagnose_dmabuf" = 1 ] || [ "$daemon_verbose" = 1 ] || [ -n "$vaapi_lib_dir" ]; then
        set -- "$@" /usr/bin/env
    fi
    if [ "$diagnose_dmabuf" = 1 ] || [ "$daemon_verbose" = 1 ]; then
        set -- "$@" DMD_VA_LOG=1
    fi
    if [ -n "$vaapi_lib_dir" ]; then
        # Replace the wrapper defaults for this run. Firefox's RDD broker
        # authorizes libraries under the canonical LD_LIBRARY_PATH entries.
        set -- "$@" "LIBVA_DRIVERS_PATH=$vaapi_lib_dir/dri" \
            "LD_PRELOAD=$vaapi_lib_dir/libtva_drm_shim_wayland.so" \
            "LD_LIBRARY_PATH=$vaapi_lib_dir:$graphics_libs"
    fi
    set -- "$@" /usr/bin/python3 "$app/run-firefox-rdd.py" "$firefox" "$app/media" \
        --fixture "$app/avc.mp4" --performance --vaapi-queue-depth "$depth"
    if [ "$vaapi_timing" = 1 ]; then set -- "$@" --vaapi-timing; fi
    # Only validated decimal arguments enter this deliberate word split.
    run_guest 60s "$@" $seek_args >"$remote/evidence/media-console.log" 2>&1 || result=1
    stop_child "$codec_pid" || result=1
    codec_pid=
    cp "$profile/media/results.json" "$remote/evidence/media.json" || result=1
    for log in "$profile/media/firefox-media.log"* "$profile/media/firefox.stderr.log"; do
        if [ -f "$log" ]; then cp "$log" "$remote/evidence/" || result=1; fi
    done
fi
exit "$result"
ANDROID

cp -- "$scripts/verify-firefox-wayland-https.py" "$scripts/run-browser-avc.py" "$scripts/run-firefox-rdd.py" "$local_stage/"
if [[ -n $codec ]]; then
    cp -- "$codec" "$local_stage/termux-va"
    cp -- "$fixture" "$local_stage/avc.mp4"
    (cd -- "$local_stage" && sha256sum termux-va avc.mp4) >"$out/media-inputs.sha256"
fi
if [[ $diagnose_dmabuf == 1 ]]; then
    cp -- "$scripts/probe-dma-heap.py" "$local_stage/"
fi

[[ $(device 'id -u') == 0 ]]
target=$(device "$cli --name='$container' pid")
[[ $target =~ ^[0-9]+$ && $target -gt 1 ]]
remote_stage=$(device 'umask 077; mktemp -d /data/local/tmp/mmga-browser.XXXXXXXX')
[[ $remote_stage =~ ^/data/local/tmp/mmga-browser[.][[:alnum:]_-]{8}$ ]]
timeout -k 2s 30s "${adb[@]}" push "$local_stage/." "$remote_stage/" >"$out/push.log" 2>&1
mmga_start_gpu_guard "$serial" "$boot" "$out"

seek_args=
if (( ${#seeks[@]} )); then printf -v seek_args ' %q' "${seeks[@]}"; fi
timeout -k 3s 135s "${adb[@]}" shell -T "test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot' || exit 65
    /system/bin/sh '$remote_stage/runner.sh' '$remote_stage' '$container' '$runtime' '$hostpid' '$firefox' '$https' '$depth' '$target' '$diagnose_dmabuf' '$vaapi_lib_dir' '$daemon_verbose' '$vaapi_timing'$seek_args" \
    >"$out/runner.log" 2>&1 &
client=$!
status=0
wait "$client" || status=$?
client=
mmga_check_gpu_guard || status=1
device "test \"\$($cli --name='$container' pid)\" = '$target'" || status=1
timeout -k 2s 25s "${adb[@]}" pull "$remote_stage/evidence" "$out/" >"$out/pull.log" 2>&1 || status=1

if [[ -n $codec ]]; then
    evidence=$out/evidence
    grep -Fq 'MediaCodec decoder: c2.mtk.avc.decoder' "$evidence/codec.log" || status=1
    grep -Fq 'SHM memfd sent over control socket' "$evidence/codec.log" || status=1
    logs=("$evidence"/firefox-media.log.child-*.moz_log)
    if [[ -f ${logs[0]} ]]; then
        python3 "$scripts/inspect-firefox-rdd-vaapi.py" "$evidence/firefox.stderr.log" "${logs[@]}" \
            >"$evidence/rdd.json" || status=1
    else
        status=1
    fi
    if (( ${#seeks[@]} )); then
        if python3 "$scripts/verify-firefox-queue-lifecycle.py" "$local_stage/avc.mp4" seek "$evidence" \
            --expected-frames "$frames" --runner-seek "${seeks[@]}" >"$evidence/seek.json"; then
            printf 'true\n' >"$evidence/rdd-frames-pass.txt"
        else
            printf 'false\n' >"$evidence/rdd-frames-pass.txt"
            status=1
        fi
    else
        awk -v expected="$frames" '
            /session end: [0-9]+ units in, [0-9]+ frames out$/ {
                output += $(NF - 2)
                sessions++
            }
            END { exit (sessions == 0 || output != expected) }
        ' "$evidence/codec.log" || status=1
        jq -e --argjson frames "$frames" '[.rdd[].vaapi_output_frames] | add == $frames' "$evidence/rdd.json" \
            >"$evidence/rdd-frames-pass.txt" || status=1
    fi
    jq -e 'any(.sandbox_state[]; .seccomp == "2" and .no_new_privs == "1")' "$evidence/media.json" \
        >"$evidence/rdd-sandbox-pass.txt" || status=1
fi
exit "$status"
