#!/usr/bin/env bash
# Play a local AVC clip in the imported rootfs's Chromium on Anland Wayland.
set -euo pipefail

usage() {
    printf 'Usage: %s ADB_SERIAL EXPECTED_BOOT_ID CONTAINER XDG_RUNTIME_DIR ANDROID_HOSTPID_EXEC ANDROID_ARM64_CODEC_DAEMON AVC_MP4 NEW_OUTPUT_DIR [--expected-frames N] [--max-dropped N] [--gpu-sandbox-start-early]\n' "${0##*/}" >&2
    printf 'Require all expected playback and decoder output frames. --max-dropped also allows that many fewer page submissions, with at least one submission required.\n' >&2
    exit 2
}

[[ $# -ge 8 ]] || usage
serial=$1 boot=$2 container=$3 runtime=$4 hostpid=$5 codec=$6 fixture=$7 out=$8
shift 8
frames=60 max_dropped=0 early_sandbox=0
while (( $# )); do
    case $1 in
        --expected-frames) [[ $# -ge 2 ]] || usage; frames=$2; shift ;;
        --max-dropped) [[ $# -ge 2 ]] || usage; max_dropped=$2; shift ;;
        --gpu-sandbox-start-early) early_sandbox=1 ;;
        *) usage ;;
    esac
    shift
done
[[ -n $serial && $boot =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] || usage
[[ $container =~ ^[[:alnum:]][[:alnum:]_-]*$ && $runtime =~ ^/tmp/mmga-anland[.][[:alnum:]_-]+$ ]] || usage
[[ $hostpid == "/data/local/tmp/${runtime##*/}/mmga-hostpid-exec" ]] || usage
[[ -s $codec && -f $codec && -s $fixture && -f $fixture ]] || usage
[[ $frames =~ ^[1-9][0-9]*$ && $max_dropped =~ ^(0|[1-9][0-9]*)$ ]] || usage

scripts=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
project=$(cd -- "$scripts/../../.." && pwd -P)
source "$project/scripts/opd2407-fault-boot.sh"
mmga_require_gpu_boot "$boot"
mkdir -- "$out"
local_stage=
remote=
client=
adb=(adb -s "$serial")
cli=/data/local/Droidspaces/bin/droidspaces

device() {
    local limit=$1 command=$2
    timeout -k 2s "$limit" "${adb[@]}" shell -n -T \
        "test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot' || exit 65
        $command"
}

cleanup() {
    local status=$?
    trap - EXIT
    trap '' HUP INT TERM
    if [[ $remote =~ ^/data/local/tmp/mmga-chromium[.][[:alnum:]_-]{8}$ ]]; then
        device 28s "if test -s '$remote/runner.pid'; then
            read pid < '$remote/runner.pid'
            case \$pid in ''|*[!0-9]*) exit 2;; esac
            if test \"\$pid\" -gt 1 && test -d /proc/\$pid &&
                awk '\$1 == \"Uid:\" && \$3 == 0 { root=1 } END { exit !root }' /proc/\$pid/status &&
                tr '\\000' '\\n' < /proc/\$pid/cmdline | grep -Fxq '$remote/runner.sh'; then
                kill -TERM \"\$pid\" || exit 2
                for delay in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22; do
                    test ! -e '$remote/runner.pid' && break
                    sleep 1
                done
            fi
            test ! -e '$remote/runner.pid' || exit 2
        fi" >>"$out/cleanup.log" 2>&1 || status=1
    fi
    if [[ -n $client ]]; then
        kill "$client" 2>/dev/null || :
        wait "$client" 2>/dev/null || :
    fi
    if [[ $remote =~ ^/data/local/tmp/mmga-chromium[.][[:alnum:]_-]{8}$ ]]; then
        if device 10s "test -d '$remote/evidence'"; then
            timeout -k 2s 20s "${adb[@]}" pull "$remote/evidence" "$out/" >"$out/pull.log" 2>&1 || status=1
        else
            status=1
        fi
        device 10s "test ! -e '$remote/runner.pid' && rm -rf -- '$remote' &&
            test ! -e '$remote' && printf 'android_stage_removed=1\\n'" >>"$out/cleanup.log" 2>&1 || status=1
    fi
    mmga_finish_gpu_guard || status=1
    if [[ -n $local_stage ]]; then rm -rf -- "$local_stage" || status=1; fi
    if [[ $status == 0 ]]; then verify_evidence || status=1; fi
    printf '%s\n' "$status" >"$out/exit-code.txt"
    printf 'Chromium AVC evidence in %s (exit %s)\n' "$out" "$status"
    exit "$status"
}

verify_evidence() {
    python3 - "$out" "$frames" "$max_dropped" "$early_sandbox" <<'PYTHON'
import csv
import json
from pathlib import Path
import re
import sys

out = Path(sys.argv[1])
evidence = out / "evidence"
frames, max_dropped, early_sandbox = map(int, sys.argv[2:])
try:
    browser = json.loads((evidence / "result.json").read_text())
    identity = dict(line.split("=", 1) for line in (evidence / "identity.txt").read_text().splitlines())
    playback = browser["avc"]
    codec = (evidence / "codec.log").read_text().splitlines()
    runner = (out / "runner.log").read_text().splitlines()
    cleanup = (evidence / "cleanup.txt").read_text().splitlines()
    host_cleanup = (out / "cleanup.log").read_text().splitlines()
    with (evidence / "process-status.tsv").open() as samples:
        processes = list(csv.DictReader(samples, delimiter="\t"))
    desktop_processes = [row for row in processes if row["uid"] == identity["uid"] and row["no_new_privs"] == "1"]
    gpu_processes = [row for row in desktop_processes if row["role"] == "gpu-process"
                     and row["panvk"] == row["vaapi"] == "1"]
    ends = [match.groups() for line in codec if (match := re.search(
        r"\[(\d+)\] session end: \d+ units in, (\d+) frames out$", line
    ))]
    session = f"[{ends[0][0]}] " if len(ends) == 1 else None
    checks = {
        "sandboxed_wayland_playback": (
            browser["pass"] is True and browser["uid"] == int(identity["uid"]) != 0
            and browser["sandbox"] == "You are adequately sandboxed."
            and browser["wayland_surface_commits"] > 0 and browser["exit"] == 0
            and playback["ended"] is True and playback["error"] is None
        ),
        "expected_playback_frames": playback["frames"] == frames,
        "presented_frames_within_limit": max(1, frames - max_dropped) <= playback["presented"] <= frames,
        "dropped_frames_within_limit": 0 <= playback["dropped"] <= max_dropped,
        "renderer_seccomp": any(row["role"] == "renderer" and row["seccomp"] == "2"
                                 and int(row["filters"]) > 0 for row in desktop_processes),
        "gpu_with_panvk_and_vaapi": bool(gpu_processes),
        "mediacodec_avc": (
            session is not None and int(ends[0][1]) == frames
            and [line for line in codec if "MediaCodec decoder:" in line] == ["MediaCodec decoder: c2.mtk.avc.decoder"]
            and any(session + "handshake ok: decoder video/avc " in line and line.endswith("transport=SHM") for line in codec)
            and any(line.endswith(session + "SHM memfd sent over control socket") for line in codec)
            and any(line.endswith(session + "EOS received, output finished") for line in codec)
        ),
        "cleanup": (
            "mmga-session-supervisor: all descendants reaped" in runner
            and "codec_exit=0" in cleanup and "guest_profile_removed=1" in cleanup
            and "android_stage_removed=1" in host_cleanup
            and any(line.endswith("termux-va exiting") for line in codec)
        ),
    }
    if early_sandbox:
        checks["gpu_seccomp_with_panvk_and_vaapi"] = any(
            row["seccomp"] == "2" and int(row["filters"]) > 0 for row in gpu_processes
        )
except (OSError, KeyError, TypeError, ValueError) as error:
    sys.exit(f"Could not verify Chromium AVC evidence: {error}")

result = {"expected_frames": frames, "presented_frames": playback["presented"], "dropped_frames": playback["dropped"],
          "max_dropped_frames": max_dropped, **checks, "pass": all(checks.values())}
(out / "acceptance.json").write_text(json.dumps(result, indent=2) + "\n")
if not result["pass"]:
    sys.exit("Chromium AVC acceptance failed: " + ", ".join(name for name in checks if not checks[name]))
PYTHON
}

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

local_stage=$(mktemp -d)
cat >"$local_stage/runner.sh" <<'ANDROID'
#!/system/bin/sh
set -eu
umask 077
stage=$1 container=$2 target=$3 target_start=$4 boot=$5 runtime=$6 hostpid=$7 early_sandbox=$8
cli=/data/local/Droidspaces/bin/droidspaces
guest=/proc/$target/root
supervisor=${hostpid%/*}/mmga-session-supervisor
evidence=$stage/evidence
profile=
codec=
browser=
sampler=

same_container() {
    [ "$("$cli" --name="$container" pid)" = "$target" ] &&
        [ "$(awk '{ sub(/^.*\) /, ""); print $20 }' "/proc/$target/stat" 2>/dev/null)" = "$target_start" ]
}

child_running() {
    [ "$(awk '$1 == "PPid:" && $2 == parent { p=1 } $1 == "State:" && $2 != "Z" { live=1 }
        END { if (p && live) print 1 }' parent="$$" "/proc/$1/status" 2>/dev/null)" = 1 ]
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

sample_browser_processes() {
    printf 'pid\trole\tuid\tno_new_privs\tseccomp\tfilters\tpanvk\tvaapi\n'
    while child_running "$browser"; do
        # Follow only this invocation's supervisor tree from Android procfs.
        pids=$(ps -A -o PID,PPID,UID | awk -v root="$browser" -v uid="$uid" '
            NR > 1 { parent[$1] = $2; owner[$1] = $3 }
            END {
                for (pid in owner) {
                    if (owner[pid] != uid) continue
                    for (p = pid; p > 1 && p in parent; p = parent[p]) {
                        if (parent[p] == root) { print pid; break }
                    }
                }
            }')
        for pid in $pids; do
            [ "/proc/$pid/exe" -ef "$guest/usr/lib/chromium/chromium" ] || continue
            start=$(awk '{ sub(/^.*\) /, ""); print $20 }' "/proc/$pid/stat" 2>/dev/null) || continue
            # Chromium may rewrite argv as one space-delimited process title.
            role=$(tr '\000' ' ' <"/proc/$pid/cmdline" 2>/dev/null |
                sed -nE 's@^/usr/lib/chromium/chromium +--type=(gpu-process|renderer)( |$).*@\1@p')
            [ "$role" = gpu-process ] || [ "$role" = renderer ] || continue
            flags=$(awk -v uid="$uid" '
                $1 == "Uid:" { same = ($2 == uid && $3 == uid && $4 == uid && $5 == uid) }
                $1 == "NoNewPrivs:" { nnp = $2 }
                $1 == "Seccomp:" { seccomp = $2 }
                $1 == "Seccomp_filters:" { filters = $2 }
                END {
                    if (!same || nnp == "" || seccomp == "" || filters == "") exit 1
                    printf "%s\t%s\t%s\t%s", uid, nnp, seccomp, filters
                }' "/proc/$pid/status" 2>/dev/null) || continue
            maps=$(awk '
                /\/libvulkan_panfrost\.so$/ { panvk = 1 }
                /\/mmga-vaapi\/dri\/libgallium_drv_video\.so$/ { vaapi = 1 }
                END { printf "%d\t%d", panvk, vaapi }
            ' "/proc/$pid/maps" 2>/dev/null) || continue
            [ "$(awk '{ sub(/^.*\) /, ""); print $20 }' "/proc/$pid/stat" 2>/dev/null)" = "$start" ] || continue
            printf '%s\t%s\t%s\t%s\n' "$pid" "$role" "$flags" "$maps"
        done
        sleep 1
    done
}

copy_result() {
    copy_status=0
    "$hostpid" --target-pid "$target" --uid "$uid" --gid "$gid" --groups "$groups" -- \
        /usr/bin/timeout -k 1s 3s /bin/sh -ec '
            test ! -L "$1" && test -f "$1" || exit 44
            exec /bin/cat -- "$1"
        ' sh "$app/work/$1" >"$evidence/$1" || copy_status=$?
    if [ "$copy_status" = 44 ]; then
        rm -f -- "$evidence/$1"
    else
        [ "$copy_status" = 0 ]
    fi
}

finish() {
    status=$?
    trap - EXIT
    trap '' HUP INT TERM
    if [ -n "$browser" ]; then stop_child "$browser" || :; fi
    if [ -n "$sampler" ]; then wait "$sampler" || status=1; fi
    if [ -n "$codec" ]; then
        codec_status=0
        stop_child "$codec" || codec_status=$?
        printf 'codec_exit=%s\n' "$codec_status" >>"$evidence/cleanup.txt"
        if [ "$codec_status" != 0 ]; then status=1; fi
    fi
    if [ -n "$profile" ]; then
        if same_container; then
            if [ -n "${app-}" ]; then
                for file in result.json result.wayland.log; do
                    copy_result "$file" || status=1
                done
            fi
            if rm -rf -- "$profile" && [ ! -e "$profile" ]; then
                printf 'guest_profile_removed=1\n' >>"$evidence/cleanup.txt"
            else
                status=1
            fi
        else
            printf 'container_identity_changed=1\n' >>"$evidence/cleanup.txt"
            status=1
        fi
    fi
    rm -f -- "$stage/runner.pid"
    exit "$status"
}

mkdir "$evidence"
trap finish EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
printf '%s\n' "$$" >"$stage/runner.pid"
same_container
test -S "$guest$runtime/wayland-0"
test -x "$guest/usr/bin/chromium"
test -x "$hostpid"
test -x "$supervisor"
test ! -L "$guest/run"
test "$(stat -c %u "$guest/run")" = 0
run_mode=$(stat -c %a "$guest/run")
case "$run_mode" in
    *[2367]?|*?[2367]) printf 'Guest /run is writable by a non-root account.\n' >&2; exit 1 ;;
esac

uid=$(stat -c %u "$guest$runtime")
gid=$(stat -c %g "$guest$runtime")
test "$uid" = "$("$cli" --name="$container" run /usr/bin/id -u mmga)"
test "$gid" = "$("$cli" --name="$container" run /usr/bin/id -g mmga)"
test "$uid" != 0
test "$gid" != 0
groups=$("$cli" --name="$container" run /usr/bin/id -G mmga)
if [ "$(stat -c %g "$guest/dev/dri/card0")" = 1000 ]; then groups="$groups 1000"; fi
groups=$(printf '%s\n' "$groups" | awk -v gid="$gid" '{
    for (i = 1; i <= NF; ++i) if ($i != gid && !seen[$i]++) {
        printf "%s%s", separator, $i; separator=",";
    }
}')
printf 'boot=%s\ninit_pid=%s\ninit_start=%s\nuid=%s\ngid=%s\ngroups=%s\nselinux=%s\nbinary=/usr/bin/chromium\n' \
    "$boot" "$target" "$target_start" "$uid" "$gid" "$groups" "$(getenforce)" >"$evidence/identity.txt"
sha256sum "$guest/usr/bin/chromium" >"$evidence/chromium.sha256"
sha256sum "$guest/usr/lib/chromium/chromium" >>"$evidence/chromium.sha256"
sha256sum "$hostpid" "$supervisor" >"$evidence/helpers.sha256"

profile=$(mktemp -d "$guest/run/mmga-chromium.XXXXXXXX")
mkdir "$profile/ipc" "$profile/work"
cp "$stage/avc.mp4" "$stage/verify-chromium-wayland-https.py" "$profile/"
chown "0:$gid" "$profile" "$profile/ipc" "$profile/avc.mp4" "$profile/verify-chromium-wayland-https.py"
chmod 0750 "$profile" "$profile/ipc"
chmod 0640 "$profile/avc.mp4" "$profile/verify-chromium-wayland-https.py"
chown "$uid:$gid" "$profile/work"
app=/run/${profile##*/}

chmod 0700 "$stage/termux-va"
"$stage/termux-va" --sock "$profile/ipc" -t -v >"$evidence/codec.log" 2>&1 &
codec=$!
for delay in 1 2 3 4 5; do
    [ -S "$profile/ipc/termux-va.sock" ] && break
    child_running "$codec" || exit 1
    sleep 1
done
test -S "$profile/ipc/termux-va.sock"
chown "0:$gid" "$profile/ipc/termux-va.sock"
chmod 0660 "$profile/ipc/termux-va.sock"
same_container
"$supervisor" "$hostpid" --target-pid "$target" --container-net --vaapi-devices \
    --uid "$uid" --gid "$gid" --groups "$groups" --chdir "$app/work" -- /usr/bin/env -i \
    HOME=/home/mmga PATH=/usr/bin:/bin LC_ALL=C.UTF-8 XDG_RUNTIME_DIR="$runtime" \
    WAYLAND_DISPLAY=wayland-0 XDG_SESSION_TYPE=wayland /bin/bash -ec '
        set -a
        source /etc/mmga/graphics.env
        set +a
        export GBM_BACKEND=dri GBM_BACKENDS_PATH=/opt/mmga/mesa-26.3.0/gbm GALLIUM_DRIVER=zink
        export LD_LIBRARY_PATH=/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu:/opt/mmga/wayland-1.26.0/lib
        export TERMUX_VA_SHM_ON_CONTROL=1 DMD_VA_LOG=1 DMD_VA_CONTIGUOUS_DMABUF=1
        app=$1
        early_sandbox=$2
        set --
        if [[ $early_sandbox == 1 ]]; then set -- --gpu-sandbox-start-early; fi
        exec /usr/bin/mmga-vaapi "$app/ipc/termux-va.sock" /usr/bin/timeout -k 3s 49s \
            /usr/bin/python3 "$app/verify-chromium-wayland-https.py" "$app/work/result.json" \
            --avc-fixture "$app/avc.mp4" --mali-vaapi --profile-parent "$app/work" "$@"
    ' bash "$app" "$early_sandbox" &
browser=$!
sample_browser_processes >"$evidence/process-status.tsv" &
sampler=$!
result=0
wait "$browser" || result=$?
wait "$sampler" || result=1
sampler=
browser=
same_container
exit "$result"
ANDROID

cp -- "$codec" "$local_stage/termux-va"
cp -- "$fixture" "$local_stage/avc.mp4"
cp -- "$scripts/verify-chromium-wayland-https.py" "$local_stage/"
(cd -- "$local_stage" && sha256sum termux-va avc.mp4 verify-chromium-wayland-https.py) >"$out/inputs.sha256"

[[ $(device 10s 'id -u') == 0 ]]
target=$(device 10s "$cli --name='$container' pid")
[[ $target =~ ^[1-9][0-9]*$ && $target -gt 1 ]]
target_start=$(device 10s "awk '{ sub(/^.*\\) /, \"\"); print \$20 }' '/proc/$target/stat'")
[[ $target_start =~ ^[0-9]+$ ]]
remote=$(device 10s 'umask 077; mktemp -d /data/local/tmp/mmga-chromium.XXXXXXXX')
[[ $remote =~ ^/data/local/tmp/mmga-chromium[.][[:alnum:]_-]{8}$ ]]
timeout -k 2s 30s "${adb[@]}" push "$local_stage/." "$remote/" >"$out/push.log" 2>&1
mmga_start_gpu_guard "$serial" "$boot" "$out"
device 70s "/system/bin/sh '$remote/runner.sh' '$remote' '$container' '$target' '$target_start' '$boot' '$runtime' '$hostpid' '$early_sandbox'" \
    >"$out/runner.log" 2>&1 &
client=$!
status=0
wait "$client" || status=$?
client=
mmga_check_gpu_guard || status=1
device 10s "test \"\$($cli --name='$container' pid)\" = '$target' &&
    test \"\$(awk '{ sub(/^.*\\) /, \"\"); print \$20 }' '/proc/$target/stat')\" = '$target_start'" || status=1
exit "$status"
