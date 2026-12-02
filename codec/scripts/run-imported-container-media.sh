#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C

project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
source "$project/scripts/opd2407-fault-boot.sh"
die() { printf 'imported-container-media: %s\n' "$*" >&2; exit 1; }
[[ $# == 3 ]] || die 'usage: run-imported-container-media.sh CONTAINER ANDROID_DAEMON FIXTURES_DIR'
container=$1
daemon_input=$(realpath -e -- "$2")
fixtures=$(realpath -e -- "$3")
[[ $container =~ ^[A-Za-z0-9_.-]+$ && -s $daemon_input ]] || die 'invalid container or daemon'
fixture_names=(avc.h264 hevc.hevc vp9.ivf av1.ivf)
for file in "${fixture_names[@]}" SHA256SUMS; do
    [[ -s $fixtures/$file && ! -L $fixtures/$file ]] || die "missing fixture input $file"
done
(cd -- "$fixtures"; sha256sum -c --strict SHA256SUMS)
command -v ffprobe >/dev/null || die 'Kubuntu ffprobe is required to validate the encoded output'

serial=${ANDROID_SERIAL:-}
if [[ -z $serial ]]; then
    mapfile -t devices < <(adb devices | awk '$2=="device" {print $1}')
    (("${#devices[@]}" == 1)) || die 'set ANDROID_SERIAL when there is not exactly one device'
    serial=${devices[0]}
fi
adb=(adb -s "$serial")
android() { timeout -k 2s 12s "${adb[@]}" shell -n -T "$1"; }
[[ $(android 'id -u') == 0 ]] || die 'use an Android root ADB shell'
boot=$(android 'cat /proc/sys/kernel/random/boot_id')
mmga_require_gpu_boot "$boot"
target=$(android "/data/local/Droidspaces/bin/droidspaces --name=$container pid")
[[ $target =~ ^[1-9][0-9]*$ ]] || die 'container must already be running'
root=/proc/$target/root
read_start="awk '{ sub(/^.*\) /, \"\"); print \$20 }' '/proc/$target/stat'"
start=$(android "$read_start")
[[ $start =~ ^[1-9][0-9]*$ ]] || die 'could not resolve container init start time'
same_boot="test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot'"
same_target="$same_boot && test \"\$($read_start)\" = '$start'"
guest_root() { android "$same_target && { $1; }"; }
ids=$(guest_root "awk -F: '\$1 == \"mmga\" { print \$3, \$4 }' '$root/etc/passwd'")
[[ $ids =~ ^([1-9][0-9]*)[[:space:]]([1-9][0-9]*)$ ]] || die 'could not resolve mmga UID and GID'
uid=${BASH_REMATCH[1]}
gid=${BASH_REMATCH[2]}

mkdir -p "$project/build/codec"
out=$(mktemp -d "$project/build/codec/imported-media.XXXXXXXX")
staging=$out/stage
inside=/var/tmp/${out##*/}
remote_staging=
guest_staged=0
daemon_pid=
daemon_job=
daemon_label=
active_job=
adb_job=
printf 'evidence=%s\n' "$out"
printf 'serial=%s\nandroid_boot=%s\ncontainer=%s\ninit_pid=%s\nmmga_uid=%s\nmmga_gid=%s\n' \
    "$serial" "$boot" "$container" "$target" "$uid" "$gid" >"$out/preflight.txt"

stop_daemon() {
    [[ -n $daemon_job ]] || return 0
    local status=0
    if [[ -n $daemon_pid ]]; then
        android "$same_boot && {
            if test /proc/$daemon_pid/exe -ef '$remote_staging/termux-va'; then
                kill -TERM $daemon_pid
            fi; }" || status=1
    fi
    if ((status)) || [[ -z $daemon_pid ]]; then
        kill "$daemon_job" 2>/dev/null || true
    fi
    wait "$daemon_job" || status=$?
    printf '%s\t%s\n' "$daemon_label" "$status" >>"$out/daemon-exit.tsv"
    daemon_pid=
    daemon_job=
    ((status == 0))
}

stop_guest() {
    [[ -n $active_job ]] || return 0
    guest_root "touch '$root$inside/stop' &&
        if read -r child <'$root$inside/work/$active_job.pid'; then
            case \"\$child\" in ''|*[!0-9]*|0|1) exit 1;; esac
            if tr '\\000' '\\n' <\"/proc/\$child/cmdline\" | grep -Fxq -- '$inside/job.sh'; then
                kill -TERM \"\$child\"
            fi
        fi"
}

cleanup() {
    local status=$?
    trap - EXIT
    trap '' TERM INT
    set +e
    {
        stop_guest || status=1
        if [[ -n $adb_job ]]; then
            kill "$adb_job" 2>/dev/null
            wait "$adb_job" 2>/dev/null
        fi
        stop_daemon || status=1
        if ((status)) && [[ -n $daemon_label ]]; then
            pull "$daemon_label.daemon.log" "$out/$daemon_label.daemon.log" || true
            if [[ $daemon_label == decode-* ]]; then
                pull "work/$daemon_label" "$out/failed-decode" || true
            fi
        fi
        if ((guest_staged)); then guest_root "rm -rf -- '$root$inside'" || status=1; fi
        if [[ -n $remote_staging ]]; then android "$same_boot && rm -rf -- '$remote_staging'" || status=1; fi
        mmga_finish_gpu_guard || status=1
    } >>"$out/cleanup.log" 2>&1
    if ((status == 0)); then
        printf 'Media decode, encode and MPV checks passed. Evidence %s\n' "$out"
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
trap 'printf "imported-container-media: line %d: %s\n" "$LINENO" "$BASH_COMMAND" >&2' ERR

mkdir -p "$staging/fixtures"
install -m 0644 -- "${fixture_names[@]/#/$fixtures/}" "$staging/fixtures/"
install -m 0644 -- "$project/codec/scripts/run-vaapi-decode-matrix.sh" "$staging/decode.sh"
install -m 0644 -- "$project/clients/mpv/scripts/run-mpv-vaapi-copy.sh" "$staging/mpv.sh"
cat >"$staging/entry.sh" <<'ENTRY'
set -eu
stage=$1
label=$2
seconds=$3
shift 3
printf '%s\n' "$$" >"$stage/work/$label.pid"
[[ ! -e $stage/stop ]] || exit 125
exec /usr/bin/timeout -k 2s "${seconds}s" /bin/bash "$stage/job.sh" "$@"
ENTRY
printf 'exec "$@"\n' >"$staging/job.sh"
(cd -- "$staging"; sha256sum -- *.sh fixtures/* >inputs.sha256)
cp -- "$staging/inputs.sha256" "$out/guest-inputs.sha256"
tar -cf "$out/inputs.tar" -C "$staging" .
install -m 0755 -- "$daemon_input" "$out/termux-va"
"${AARCH64_CC:-aarch64-linux-gnu-gcc}" -O2 -Wall -Wextra -Werror -static \
    -o "$out/executor" "$project/scripts/mmga-hostpid-exec.c"
(cd -- "$out"; sha256sum -- termux-va executor >android.sha256)

mmga_start_gpu_guard "$serial" "$boot" "$out" || die 'GPU guard preflight failed'
new_stage=$(android "$same_boot && umask 077 && mktemp -d /data/local/tmp/mmga-va.XXXXXX")
[[ $new_stage =~ ^/data/local/tmp/mmga-va\.[A-Za-z0-9]{6}$ ]] || die 'invalid Android staging directory'
remote_staging=$new_stage
timeout -k 2s 30s "${adb[@]}" push "$out/executor" "$out/termux-va" "$out/android.sha256" \
    "$out/inputs.tar" "$remote_staging/" >"$out/transfer.log"
guest_root "mkdir -m 0755 '$root$inside'"
guest_staged=1
guest_root "cd '$remote_staging' && sha256sum -c android.sha256 && chmod 0700 executor termux-va &&
    cd '$root$inside' && '$root/lib/ld-linux-aarch64.so.1' --library-path '$root/usr/lib/aarch64-linux-gnu' \
        '$root/usr/bin/tar' -xf '$remote_staging/inputs.tar' && chmod 0755 . &&
    sha256sum -c inputs.sha256 && mkdir -m 0700 work && chown $uid:$gid work" >>"$out/transfer.log"

run_guest() {
    local label=$1 seconds=$2 argument quoted command result=0
    shift 2
    mmga_check_gpu_guard
    command="$same_target && exec '$remote_staging/executor' --target-pid $target --uid $uid --gid $gid"
    command+=" --groups 786,1000 --vaapi-devices --chdir '$inside/work' -- /usr/bin/env -i"
    command+=" PATH=/usr/bin:/bin LC_ALL=C HOME='$inside/work' XDG_RUNTIME_DIR='$inside/work'"
    command+=" /bin/bash '$inside/entry.sh' '$inside' '$label' $seconds"
    for argument in "$@"; do
        printf -v quoted '%q' "$argument"
        command+=" $quoted"
    done
    active_job=$label
    timeout -k 2s "$((seconds + 8))s" "${adb[@]}" shell -n -T "$command" >"$out/$label.log" 2>&1 &
    adb_job=$!
    wait "$adb_job" || result=$?
    adb_job=
    ((result == 0)) || return "$result"
    active_job=
    mmga_check_gpu_guard
    guest_root :
}

pull() {
    guest_root :
    timeout -k 2s 20s "${adb[@]}" pull "$root$inside/$1" "$2" >>"$out/transfer.log"
}

start_daemon() {
    local label=$1 ipc=$root$inside/ipc-$1 pid_file=$root$inside/$1.daemon.pid
    daemon_label=$label
    mmga_check_gpu_guard
    guest_root "mkdir -m 0755 '$ipc'"
    timeout -k 2s 110s "${adb[@]}" shell -n -T "$same_target && {
        printf '%s\\n' \"\$\$\" >'$pid_file' &&
        exec '$remote_staging/termux-va' --sock '$ipc' -t -v >'$root$inside/$label.daemon.log' 2>&1; }" &
    daemon_job=$!
    daemon_pid=$(guest_root "for i in 1 2 3 4 5 6 7 8 9 10; do
        if test -s '$pid_file'; then cat '$pid_file'; exit; fi
        sleep 0.2
    done
    exit 1")
    [[ $daemon_pid =~ ^[1-9][0-9]+$ ]] || die 'could not start the Android daemon'
    socket=$inside/ipc-$label/termux-va.sock
    guest_root "for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
        if test -S '$root$socket' && test /proc/$daemon_pid/exe -ef '$remote_staging/termux-va'; then
            chmod 0666 '$root$socket'; exit
        fi
        sleep 0.2
    done
    exit 1"
}

run_guest preflight 10 /bin/bash -ec 'id; test -w /dev/mali0
    for device in /dev/video*; do test ! -e "$device"; done
    command -v ffmpeg mpv
    dpkg-query -W mmga-vaapi ffmpeg mpv
    sha256sum -c /usr/share/doc/mmga-vaapi/runtime.sha256'

printf 'transport\tcodec\tframes\tdecoder\n' >"$out/decode.tsv"
printf 'session\texit\n' >"$out/daemon-exit.tsv"
for transport in 0 1; do
    for codec in avc hevc vp9 av1; do
        label=decode-$transport-$codec
        start_daemon "$label"
        run_guest "$label" 45 /usr/bin/env "TERMUX_VA_SHM_ON_CONTROL=$transport" "MMGA_VAAPI_CODEC=$codec" \
            /bin/bash "$inside/decode.sh" run "$socket" "$inside/fixtures" "$inside/work/$label" /usr/bin/mmga-vaapi
        stop_daemon
        pull "$label.daemon.log" "$out/$label.daemon.log"
        pull "work/$label/$codec" "$out/$label"
        cmp -- "$out/$label/software.checksums.tsv" "$out/$label/vaapi.checksums.tsv"
        if ((transport)); then
            grep -Fq 'SHM memfd sent over control socket' "$out/$label.daemon.log"
        else
            grep -Fq 'SHM handed over' "$out/$label.daemon.log"
        fi
        decoder=$(sed -nE 's/.*MediaCodec decoder: ([^ ]+).*/\1/p' "$out/$label.daemon.log" | sort -u)
        [[ $decoder == "c2.mtk.$codec.decoder" ]] || die "unexpected MediaCodec decoder for $codec: $decoder"
        printf '%s\t%s\t30\t%s\n' "$transport" "$codec" "$decoder" | tee -a "$out/decode.tsv"
    done
done

start_daemon encode
printf 'codec\tprofile\tframes\tsha256\n' >"$out/encode.tsv"
for request in h264:main h264:high hevc:main; do
    codec=${request%:*}
    profile=${request#*:}
    label=encode-$codec-$profile
    file=$label.$codec
    run_guest "$label" 25 /usr/bin/mmga-vaapi "$socket" ffmpeg -hide_banner -nostdin -loglevel error -xerror \
        -vaapi_device /dev/mali0 -f h264 -framerate 30 -i "$inside/fixtures/avc.h264" \
        -vf format=nv12,hwupload -frames:v 30 -c:v "${codec}_vaapi" -profile:v "$profile" \
        -b:v 3M -rc_mode CBR -g 30 -bf 0 -f "$codec" "$inside/work/$file"
    pull "work/$file" "$out/$file"
    ffprobe -v error -select_streams v:0 -count_frames -show_entries stream=codec_name,profile,width,height,nb_read_frames \
        -of default=noprint_wrappers=1 "$out/$file" >"$out/$file.ffprobe"
    for field in "codec_name=$codec" "profile=${profile^}" width=1280 height=720 nb_read_frames=30; do
        grep -Fxq "$field" "$out/$file.ffprobe"
    done
    digest=$(sha256sum -- "$out/$file")
    printf '%s\t%s\t30\t%s\n' "$codec" "${profile^}" "${digest%% *}" | tee -a "$out/encode.tsv"
done
stop_daemon
pull encode.daemon.log "$out/encode.daemon.log"
grep -Fq c2.mtk.avc.encoder "$out/encode.daemon.log"
grep -Fq c2.mtk.hevc.encoder "$out/encode.daemon.log"

start_daemon mpv
run_guest mpv 65 /usr/bin/mmga-vaapi "$socket" /usr/bin/env "OUT_DIR=$inside/work/mpv" \
    "MMGA_MPV_FIXTURE=$inside/fixtures/avc.h264" MMGA_MPV_VAAPI_DEVICE=/dev/mali0 \
    TVA_DRM_SHIM=/usr/lib/aarch64-linux-gnu/mmga-vaapi/libtva_drm_shim_wayland.so \
    /bin/bash "$inside/mpv.sh"
stop_daemon
pull mpv.daemon.log "$out/mpv.daemon.log"
for file in frames.sha256 mpv.stdout.log mpv.verbose.log; do
    pull "work/mpv/$file" "$out/$file"
done
grep -Fq 'c2.mtk.avc.decoder' "$out/mpv.daemon.log"
cat -- "$out/mpv.log"
mmga_check_gpu_guard
