#!/usr/bin/env bash
set -euo pipefail
umask 022

project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
source "$project/scripts/opd2407-fault-boot.sh"
fail() { printf 'run-cts-rootfs: %s\n' "$*" >&2; exit 1; }

usage() {
    printf '%s\n' 'Usage: run-cts-rootfs.sh VERIFY_DIR CTS_BIN_DIR [CASES_TSV]' \
        '       run-cts-rootfs.sh --container RUNNING_CONTAINER CTS_BIN_DIR VECTOR_ADD [CASES_TSV]' >&2
    exit 2
}

live=0
if [[ ${1:-} == --container ]]; then
    [[ $# -ge 4 && $# -le 5 ]] || usage
    live=1
    container=$2
    bin_dir=$(realpath -e -- "$3")
    vector=$(realpath -e -- "$4")
    [[ -f $vector && -x $vector ]] || fail 'missing ARM64 vector-add executable'
    seconds=${OPENCL_TIMEOUT_SECONDS:-240}
    if [[ $# == 5 ]]; then
        rows=$(<"$5")
    else
        rows=$(cat "$project/opencl/cts-expanded-cases.tsv" "$project/opencl/cts-image-extra-cases.tsv")
    fi
else
    [[ $# -ge 2 && $# -le 3 ]] || usage
    verify=$(realpath -e -- "$1")
    bin_dir=$(realpath -e -- "$2")
    root="$verify/root"
    container=${DROIDSPACES_CONTAINER:-Debian}
    seconds=${OPENCL_TIMEOUT_SECONDS:-60}
    rows=$(<"${3:-"$project/opencl/cts-cases.tsv"}")
    [[ $project$verify =~ ^[A-Za-z0-9._/-]+$ ]] || fail 'repository and verification paths must be shell-safe'
    [[ $verify == "$project"/build/rootfs-verify/* && -d $root && ! -L $root ]] ||
        fail 'use a disposable extraction made by verify-rootfs.sh'
    grep -Eq '^[^ ]+ PASS: ' "$verify/verify.log" || fail 'rootfs verification did not pass'
    export ADB_SERVER_SOCKET=${ADB_SERVER_SOCKET:-tcp:127.0.0.1:15037}
fi
[[ $seconds =~ ^[1-9][0-9]{0,2}$ && $container =~ ^[A-Za-z0-9_.-]+$ ]] || fail 'invalid timeout or container name'
command -v jq >/dev/null || fail 'jq is required to read CTS result files'
tests=()
cases=()
gates=()
binaries=()
resources=()
declare -A selected_binaries=() selected_cases=()
row_pattern=$'^([^\t]+)\t([^\t]+)\t(required|optional)$'
while IFS= read -r row || [[ -n $row ]]; do
    [[ -z $row || $row == \#* ]] && continue
    [[ $row =~ $row_pattern ]] || fail "invalid CTS case matrix row: $row"
    test="${BASH_REMATCH[1]}"
    case_name="${BASH_REMATCH[2]}"
    gate="${BASH_REMATCH[3]}"
    [[ $test =~ ^test_[A-Za-z0-9_]+$ && $case_name =~ ^[A-Za-z0-9_.-]+$ &&
       $case_name != -* && $case_name != all && $case_name != cpu && $case_name != gpu &&
       $case_name != accelerator && $case_name != custom && $case_name != randomize &&
       $case_name != CL_DEVICE_TYPE_* && ! $case_name =~ ^([0-9]+|(pid|id).+)$ ]] ||
        fail "invalid CTS case selector: $test $case_name"
    key="$test/$case_name"
    [[ -z ${selected_cases[$key]:-} ]] || fail "duplicate CTS case: $key"
    selected_cases[$key]=1
    if [[ -z ${selected_binaries[$test]:-} ]]; then
        [[ -f $bin_dir/$test && -x $bin_dir/$test ]] || fail "missing CTS executable: $test"
        selected_binaries[$test]=1
        binaries+=("$test")
    fi
    tests+=("$test")
    cases+=("$case_name")
    gates+=("$gate")
done <<< "$rows"
(("${#tests[@]}" > 0)) || fail 'empty CTS case matrix'
if [[ -n ${selected_binaries[test_compiler]:-} ]]; then
    resources=(includeTestDirectory/testIncludeFile.h secondIncludeTestDirectory/testIncludeFile.h
        spirv_bin/write_kernel.spv32 spirv_bin/write_kernel.spv64)
    for path in "${resources[@]}"; do
        [[ -s $bin_dir/$path && ! -L $bin_dir/$path ]] || fail "missing CTS compiler resource: $path"
    done
fi
valid_vendor() {
    case $1 in
        /usr/lib/aarch64-linux-gnu/mmga/libclvk.so|/opt/mmga/opencl/lib/libclvk.so) return 0 ;;
        *) fail 'unexpected clvk vendor path' ;;
    esac
}
verify_binary() {
    local path=$1 manifest=$2 expected actual
    expected=$(awk -v path="$path" '$2 == path { print $1 }' "$manifest")
    actual=$(sha256sum "$root$path")
    [[ ${actual%% *} == "$expected" ]] || fail "$path differs from verification"
}
manifest=/etc/OpenCL/vendors/mmga-clvk.icd
panvk_library=/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so
panvk_icd=/usr/share/vulkan/icd.d/mmga-panvk.json
panvk_icd_selects_library() {
    jq -es --arg library "$panvk_library" 'length == 1 and .[0].ICD.library_path == $library' \
        >/dev/null
}

if ((!live)); then
    [[ -c /dev/mali0 && -d /dev/dma_heap && -d $root/proc && -d $root/tmp ]] || fail 'missing device or mount path'
    [[ -f $root$manifest && ! -L $root$manifest ]] || fail 'default clvk manifest is missing or invalid'
    vendor=$(<"$root$manifest")
    valid_vendor "$vendor"
    cmp -s "$root$manifest" <(printf '%s\n' "$vendor") || fail 'invalid default clvk manifest'
    for path in "$root$manifest" "$root$vendor"; do
        [[ -f $path && ! -L $path && $(stat -c '%a %u:%g' "$path") == '644 0:0' ]] ||
            fail "expected a regular root-owned mode-0644 file: $path"
    done
    shopt -s nullglob
    manifests=("$root"/etc/OpenCL/vendors/*.icd)
    shopt -u nullglob
    (("${#manifests[@]}" == 1)) || fail 'the extracted root must contain only the clvk ICD'
    verify_binary "$vendor" "$verify/clvk.sha256"
    [[ -f $root$panvk_icd && ! -L $root$panvk_icd ]] &&
        panvk_icd_selects_library < "$root$panvk_icd" || fail 'the Vulkan ICD does not select the verified PanVK library'
    verify_binary "$panvk_library" "$verify/binaries.sha256"
fi

serial=${ANDROID_SERIAL:-}
if [[ -z $serial ]]; then
    mapfile -t devices < <(adb devices | awk '$2 == "device" {print $1}')
    (("${#devices[@]}" == 1)) || fail 'set ANDROID_SERIAL when there is not exactly one device'
    serial=${devices[0]}
fi
adb_cmd=(adb -s "$serial")
boot_id=$("${adb_cmd[@]}" shell -n cat /proc/sys/kernel/random/boot_id | tr -d '\r') || fail 'could not read Android boot'
mmga_require_gpu_boot "$boot_id" || exit 1
root_adb=("${adb_cmd[@]}" shell -n)
if ((live)); then
    [[ $("${root_adb[@]}" id -u) == 0 ]] || fail 'the running-container mode requires an Android root ADB shell'
else
    root_adb+=(su -c)
fi
pid=$("${root_adb[@]}" "/data/local/Droidspaces/bin/droidspaces --name=$container pid" | tr -d '\r')
[[ $pid =~ ^[1-9][0-9]*$ ]] || fail 'could not resolve the outer Debian init PID'
host_pid_ns=$("${root_adb[@]}" 'readlink /proc/1/ns/pid' | tr -d '\r')
[[ $host_pid_ns =~ ^pid:\[[1-9][0-9]*\]$ ]] || fail 'could not identify the Android PID namespace'
pid_inode=${host_pid_ns#pid:\[}
pid_inode=${pid_inode%\]}

stamp=$(date -u +%Y%m%dT%H%M%SZ)
mkdir -p "$project/build/opencl/smoke-evidence"
evidence=$(mktemp -d "$project/build/opencl/smoke-evidence/opd2407-cts-$stamp.XXXXXXXX")

prepare_live() {
    root=/proc/$pid/root
    local start_time='awk '\''{ sub(/^.*\) /, ""); print $20 }'\'' '"'/proc/$pid/stat'"
    local start
    start=$(timeout 8s "${root_adb[@]}" "$start_time")
    [[ $start =~ ^[1-9][0-9]*$ ]] || fail 'running container init disappeared'
    same_boot="test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot_id'"
    same_target="$same_boot && test \"\$($start_time)\" = '$start'"
    live_root() { timeout -k 2s 15s "${root_adb[@]}" "$same_target && { $1; }"; }
    live_root "test -c '$root/dev/mali0' && test -d '$root/dev/dma_heap' &&
        test -d '$root/var/tmp' && test -f '$root$manifest' && test ! -L '$root$manifest'" ||
        fail 'the running container needs the project OpenCL package and GPU Access'
    local desktop_ids
    desktop_ids=$(live_root "awk -F: '\$1 == \"mmga\" { print \$3, \$4 }' '$root/etc/passwd'")
    [[ $desktop_ids =~ ^([1-9][0-9]*)[[:space:]]([1-9][0-9]*)$ ]] ||
        fail 'could not resolve the running container mmga UID and GID'
    desktop_uid=${BASH_REMATCH[1]}
    desktop_gid=${BASH_REMATCH[2]}
    vendor=$(live_root "cat '$root$manifest'")
    valid_vendor "$vendor"
    live_root "cat '$root$manifest'" | cmp -s - <(printf '%s\n' "$vendor") ||
        fail 'invalid default clvk manifest'
    live_root "set -- '$root/etc/OpenCL/vendors/'*.icd; test \"\$#\" -eq 1 &&
        test -f '$root$vendor' && test ! -L '$root$vendor' &&
        test -f '$root$panvk_icd' && test ! -L '$root$panvk_icd' &&
        test -f '$root$panvk_library' && test ! -L '$root$panvk_library' &&
        test \"\$(stat -c '%a %u:%g' '$root$manifest')\" = '644 0:0' &&
        test \"\$(stat -c '%a %u:%g' '$root$vendor')\" = '644 0:0'" ||
        fail 'invalid running-container driver files'
    live_root "cat '$root$panvk_icd'" | panvk_icd_selects_library ||
        fail 'the running container Vulkan ICD does not select the PanVK library'
    live_root "cd '$root' && sha256sum '.$vendor' '.$panvk_library' '.$panvk_icd'" >"$evidence/driver.sha256"
    "${AARCH64_CC:-aarch64-linux-gnu-gcc}" -O2 -Wall -Wextra -Werror -static \
        -o "$evidence/executor" "$project/scripts/mmga-hostpid-exec.c"
    inside=/var/tmp/${evidence##*/}
    runtime=$evidence/stage
    mkdir -m 0755 -- "$runtime"
    install -m 0755 -- "$vector" "$runtime/vector-add"
    binaries+=(vector-add)
    tests=(vector-add "${tests[@]}")
    cases=(vector-add.bin "${cases[@]}")
    gates=(required "${gates[@]}")
    vector_sha=8b036807d793e14ce8722e017c3c47eee9da5a8a5752d3837498f1fd205b2a24
}

if ((live)); then
    prepare_live
else
    runtime=$(mktemp -d "$root/tmp/mmga-cts-$stamp.XXXXXXXX")
    inside=${runtime#"$root"}
    cc -O2 -Wall -Wextra -Werror -static -o "$evidence/executor" "$project/scripts/mmga-hostpid-exec.c"
fi
for test in "${binaries[@]}"; do
    [[ $test != vector-add ]] || continue
    install -m 0755 -- "$bin_dir/$test" "$runtime/$test"
done
for path in "${resources[@]}"; do
    install -D -m 0644 -- "$bin_dir/$path" "$runtime/$path"
done
chmod 0755 "$runtime"
if ((!live)); then
    install -d -m 0700 -o 62000 -g 62000 "$runtime/run"
    if [[ -d $runtime/spirv_bin ]]; then
        ln -s ../spirv_bin "$runtime/run/spirv_bin"
    fi
    [[ -e $root/dev/mali0 ]] || touch "$root/dev/mali0"
    mkdir -p "$root/dev/dma_heap"
fi

{
    printf 'device_serial=%s container=%s target_pid=%s root=%s\n' "$serial" "$container" "$pid" "$root"
    printf 'android_boot_id=%s\nhost_pid_namespace=%s\n' "$boot_id" "$host_pid_ns"
    if ((live)); then
        printf 'guest_uid=%s\nguest_gid=%s\n' "$desktop_uid" "$desktop_gid"
        cat "$evidence/driver.sha256"
    else
        cat "$verify/artifact.sha256" "$verify/clvk.sha256" "$verify/binaries.sha256"
        sha256sum -- "$root$panvk_icd"
    fi
    (cd "$runtime"; sha256sum -- "${binaries[@]}" "${resources[@]}")
} > "$evidence/preflight.txt"
printf '%s\n' "$rows" >"$evidence/cases.tsv"

faults=$mmga_gpu_fault_pattern
scan_faults() {
    local snapshot
    snapshot=$(timeout 8s "${root_adb[@]}" \
        'cat /proc/sys/kernel/random/boot_id && dmesg') || return 1
    [[ $snapshot == "$boot_id"$'\n'* && -n ${snapshot#*$'\n'} ]] || return 1
    grep -Ei "$faults" <<< "${snapshot#*$'\n'}" || [[ $? == 1 ]]
}
scan_faults > "$evidence/kernel-before.txt" || fail "kernel preflight unavailable: $evidence"
[[ ! -s $evidence/kernel-before.txt ]] || fail "existing fault markers; no GPU tests run: $evidence"

adb_launcher="/data/local/tmp/${runtime##*/}"
device_stage=
live_runtime_created=0
watcher=
active_case=
active_test=
stop_case() {
    [[ -n $active_case ]] || return 0
    # Also block an ADB shell that has not reached its exec yet.
    if ((live)); then
        timeout -k 1s 3s "${root_adb[@]}" "$same_target && {
            touch '$root$inside/stop' &&
            read -r cts_pid <'$root$inside/run/$active_case.pid' &&
            case \"\$cts_pid\" in ''|*[!0-9]*|0|1) exit 1;; esac &&
            tr '\\000' '\\n' <\"/proc/\$cts_pid/cmdline\" | grep -Fxq -- '$inside/$active_test' &&
            tr '\\000' '\\n' <\"/proc/\$cts_pid/cmdline\" | grep -Fxq -- /usr/bin/timeout &&
            kill -TERM \"\$cts_pid\"; }" >/dev/null 2>&1 || true
        return
    fi
    touch "$runtime/stop"
    local cts_pid
    read -r cts_pid 2>/dev/null < "$runtime/run/$active_case.pid" || return 0
    [[ $cts_pid =~ ^[1-9][0-9]*$ ]] || return 0
    timeout 3s "${adb_cmd[@]}" shell -n su -c \
        "tr '\\000' '\\n' </proc/$cts_pid/cmdline | grep -Fxq -- $inside/$active_test &&
         tr '\\000' '\\n' </proc/$cts_pid/cmdline | grep -Fxq -- /usr/bin/timeout &&
         kill -TERM $cts_pid" >/dev/null 2>&1 || true
}
cleanup() {
    local status=$?
    trap - EXIT
    stop_case
    if [[ -n $watcher ]]; then
        kill "$watcher" 2>/dev/null || true
        wait "$watcher" 2>/dev/null || true
    fi
    if ((live)); then
        if ((live_runtime_created)); then
            live_root "rm -rf -- '$root$inside'" >/dev/null || status=1
        fi
        if [[ -n $device_stage ]]; then
            timeout -k 2s 8s "${root_adb[@]}" "$same_boot && rm -rf -- '$device_stage'" >/dev/null || status=1
        fi
    else
        timeout 5s "${adb_cmd[@]}" shell -n rm -f "$adb_launcher" >/dev/null 2>&1 || true
    fi
    printf 'evidence=%s\n' "$evidence"
    exit "$status"
}

stage_live() {
    # The helper creates a private mount namespace and installs an Android
    # host-PID proc mount before dropping to the guest desktop account.
    cat >"$runtime/run-case.sh" <<'CASE'
set -eu
inside=$1
seconds=$2
test=$3
case_name=$4
host_pid_ns=$5
prefix=$6
process_pid_ns=$(readlink /proc/self/ns/pid)
printf 'process_pid_namespace=%s\n' "$process_pid_ns"
[[ $process_pid_ns == "$host_pid_ns" ]] || exit 126
cd "$inside/run"
printf '%s\n' "$$" >"$prefix.pid"
[[ ! -e $inside/stop ]] || exit 125
if [[ $test == test_kernel_image_methods ]]; then
    exec /usr/bin/timeout -k 3s "${seconds}s" /usr/bin/stdbuf -oL "$inside/$test" "$case_name" debug_trace
fi
exec /usr/bin/timeout -k 3s "${seconds}s" "$inside/$test" "$case_name"
CASE
    (cd "$runtime"; sha256sum -- run-case.sh "${binaries[@]}" "${resources[@]}" >inputs.sha256)
    tar -cf "$evidence/inputs.tar" -C "$runtime" .
    device_stage=$(live_root 'umask 077; mktemp -d /data/local/tmp/mmga-cts.XXXXXX')
    if [[ ! $device_stage =~ ^/data/local/tmp/mmga-cts\.[A-Za-z0-9]{6}$ ]]; then
        device_stage=
        fail 'could not allocate an Android staging directory'
    fi
    adb_launcher=$device_stage/executor
    timeout -k 2s 45s "${adb_cmd[@]}" push "$evidence/executor" "$evidence/inputs.tar" "$device_stage/" \
        >"$evidence/transfer.log"
    live_root "mkdir -m 0755 -- '$root$inside'"
    live_runtime_created=1
    live_root "chmod 0700 '$adb_launcher' && cd '$root$inside' &&
        '$root/lib/ld-linux-aarch64.so.1' --library-path '$root/usr/lib/aarch64-linux-gnu' \
            '$root/usr/bin/tar' -xf '$device_stage/inputs.tar' && chmod 0755 . &&
        sha256sum -c inputs.sha256 && mkdir -m 0700 run && chown $desktop_uid:$desktop_gid run &&
        { test ! -d spirv_bin || ln -s ../spirv_bin run/spirv_bin; }" >>"$evidence/transfer.log"
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
if ((live)); then
    stage_live
else
    "${adb_cmd[@]}" push "$evidence/executor" "$adb_launcher" >/dev/null
    "${adb_cmd[@]}" shell -n chmod 755 "$adb_launcher"
fi
"${root_adb[@]}" 'dmesg -W' > "$evidence/kernel-live.log" 2>&1 &
watcher=$!
sleep 1
kill -0 "$watcher" &&
    ! grep -Eqi '^dmesg: (invalid option|unrecognized option|not permitted|permission denied)' "$evidence/kernel-live.log" ||
    fail "kernel watcher failed; no GPU tests run: $evidence"

printf 'test\tcase\texit\tresult\tgate\n' > "$evidence/results.tsv"
printf 'test\tcase\tbefore_utc\tafter_utc\n' > "$evidence/case-windows.tsv"
if ((live)); then
    printf 'image_type\tpassed\ttotal\n' > "$evidence/image-subtests.tsv"
    declare -A image_counts=([1D]=140 [1Darray]=140 [1Dbuffer]=92 [2D]=140 [2Darray]=140 [3D]=140)
fi
matrix_passed=1
for index in "${!tests[@]}"; do
    test=${tests[$index]}
    case_name=${cases[$index]}
    gate=${gates[$index]}
    prefix="$test--$case_name"
    before=$(date -u +%FT%TZ)
    scan_faults > "$evidence/$prefix.kernel-before.txt" || fail "kernel log unavailable before $test: $evidence"
    if [[ -s $evidence/$prefix.kernel-before.txt ]] || grep -Eqi "$faults" "$evidence/kernel-live.log"; then
        fail "kernel fault before $test; no further GPU tests: $evidence"
    fi
    kill -0 "$watcher" || fail "kernel watcher stopped before $test: $evidence"
    active_case=$prefix
    active_test=$test
    if ((live)); then
        command="$same_target && exec '$adb_launcher' --target-pid $pid --uid $desktop_uid --gid $desktop_gid --groups 786,1000"
        command+=" --chdir '$inside/run' -- /usr/bin/env -i PATH=/usr/bin:/bin HOME='$inside/run'"
        command+=" XDG_RUNTIME_DIR='$inside/run' VK_DRIVER_FILES='$panvk_icd' CL_DEVICE_TYPE=CL_DEVICE_TYPE_GPU"
        command+=" CL_CONFORMANCE_RESULTS_FILENAME='$prefix.json'"
        command+=" /bin/bash '$inside/run-case.sh' '$inside' $seconds '$test' '$case_name' '$host_pid_ns' '$prefix'"
        timeout -k 3s "$((seconds + 15))s" "${root_adb[@]}" "$command" > "$evidence/$prefix.log" 2>&1 &
    else
        command="$adb_launcher --target-pid $pid --chdir / -- /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin"
        command+=" /usr/bin/unshare --mount --propagation private /bin/bash -s -- $root $inside $seconds $test $case_name $pid_inode $prefix"
        timeout -k 3s "$((seconds + 15))s" "${adb_cmd[@]}" shell -T su -c "$command" \
            > "$evidence/$prefix.log" 2>&1 <<'RUN_IN_PRIVATE_MOUNT' &
set -euo pipefail
root=$1
inside=$2
seconds=$3
test=$4
case_name=$5
pid_inode=$6
prefix=$7
mount --bind /dev/mali0 "$root/dev/mali0"
mount --bind /dev/dma_heap "$root/dev/dma_heap"
mount --bind /proc "$root/proc"
exec chroot "$root" /usr/bin/setpriv --reuid 62000 --regid 62000 --groups 786 --no-new-privs \
    /usr/bin/env -i PATH=/usr/bin:/bin HOME="$inside/run" XDG_RUNTIME_DIR="$inside/run" \
    VK_DRIVER_FILES=/usr/share/vulkan/icd.d/mmga-panvk.json CL_DEVICE_TYPE=CL_DEVICE_TYPE_GPU \
    CL_CONFORMANCE_RESULTS_FILENAME="$prefix.json" \
    /bin/bash -c '
        set -eu
        process_pid_ns=$(readlink /proc/self/ns/pid)
        printf "process_pid_namespace=%s\n" "$process_pid_ns"
        [ "$process_pid_ns" = "pid:[$5]" ] || exit 126
        cd "$1/run"
        printf "%s\n" "$$" > "$6.pid"
        [ ! -e "$1/stop" ] || exit 125
        exec /usr/bin/timeout -k 3s "${2}s" "$1/$3" "$4"
    ' bash "$inside" "$seconds" "$test" "$case_name" "$pid_inode" "$prefix"
RUN_IN_PRIVATE_MOUNT
    fi
    workload=$!
    interrupted=0
    while kill -0 "$workload" 2>/dev/null; do
        if ((interrupted)) || ! kill -0 "$watcher" 2>/dev/null ||
            grep -Eqi "$faults" "$evidence/kernel-live.log"; then
            interrupted=1
            stop_case
        fi
        sleep 0.1
    done
    status=0
    wait "$workload" || status=$?
    if ((interrupted || status == 124 || status == 137)); then
        stop_case
    fi
    active_case=
    verdict=unreported
    if [[ $test == vector-add ]]; then
        if ((status == 0)) &&
            grep -Fxq 'OPENCL_PLATFORM=clvk' "$evidence/$prefix.log" &&
            grep -Fxq 'OPENCL_DEVICE=Mali-G615 MC6' "$evidence/$prefix.log" &&
            grep -Fxq 'VECTOR_ADD_ITEMS=65536' "$evidence/$prefix.log" &&
            grep -Fxq 'VECTOR_ADD_RESULT=PASS' "$evidence/$prefix.log" &&
            live_root "test ! -L '$root$inside/run/$case_name' && cat '$root$inside/run/$case_name'" > "$evidence/$case_name" &&
            printf '%s  %s\n' "$vector_sha" "$evidence/$case_name" | sha256sum -c - > "$evidence/vector-add.sha256"; then
            verdict=pass
        fi
    else
        json="$runtime/run/$prefix.json"
        if ((live)); then
            live_root "test -f '$root$inside/run/$prefix.json' && test ! -L '$root$inside/run/$prefix.json' &&
                cat '$root$inside/run/$prefix.json'" >"$evidence/$prefix.json" || true
        elif [[ -f $json && ! -L $json ]]; then
            cp -- "$json" "$evidence/$prefix.json"
        fi
        if [[ -s $evidence/$prefix.json ]]; then
            verdict=$(bash "$project/opencl/scripts/classify-cts-result.sh" \
                "$inside/$test" "$case_name" "$status" < "$evidence/$prefix.json") || verdict=invalid
        fi
    fi
    if ((interrupted)); then
        verdict=interrupted
    elif [[ $test != vector-add ]] && ((status <= 1)) &&
        ! grep -Eq '^Compute Device Name = Mali-G615 MC6, Compute Device Vendor = ARM, Compute Device Version = OpenCL 3\.0 CLVK on Vulkan ' \
            "$evidence/$prefix.log"; then
        verdict=wrong-device
    fi
    if ((live)) && [[ $test == test_kernel_image_methods && $verdict == pass ]]; then
        if ! awk -v name="$case_name" -v expected="${image_counts[$case_name]:-0}" '
            /^PASSED [0-9]+ of [0-9]+ sub-tests\.$/ {
                passed = $2
                total = $4
                found++
            }
            END {
                if (found != 1 || passed <= 0 || passed != total || (expected && total != expected)) exit 1
                printf "%s\t%d\t%d\n", name, passed, total
            }
        ' "$evidence/$prefix.log" >> "$evidence/image-subtests.tsv"; then
            verdict=invalid
        fi
    fi
    printf '%s\t%s\t%d\t%s\t%s\n' "$test" "$case_name" "$status" "$verdict" "$gate" |
        tee -a "$evidence/results.tsv"
    if [[ $verdict != pass && ( $verdict != skip || $gate == required ) ]]; then
        matrix_passed=0
    fi
    sleep 1
    scan_faults > "$evidence/$prefix.kernel-after.txt" || fail "kernel log became unavailable: $evidence"
    printf '%s\t%s\t%s\t%s\n' "$test" "$case_name" "$before" "$(date -u +%FT%TZ)" >> "$evidence/case-windows.tsv"
    if ((interrupted)) || [[ -s $evidence/$prefix.kernel-after.txt ]] ||
        grep -Eqi "$faults" "$evidence/kernel-live.log"; then
        fail "kernel guard stopped the workload or found a fault; no further GPU tests: $evidence"
    fi
    kill -0 "$watcher" || fail "kernel watcher stopped; no further GPU tests: $evidence"
    case $status in
        124|137) fail "workload timeout; no further GPU tests: $evidence" ;;
        125|126|127) fail "workload could not start; no further GPU tests: $evidence" ;;
        0|1) ;;
        *) fail "workload exited abnormally; no further GPU tests: $evidence" ;;
    esac
    [[ $verdict != wrong-device ]] || fail "expected Mali-G615 with CLVK; no further GPU tests: $evidence"
    if ((live)); then
        live_root : || fail "running container changed; no further GPU tests: $evidence"
        [[ $test != vector-add || $verdict == pass ]] ||
            fail "vector-add did not produce the expected Mali-G615 readback; no CTS cases run: $evidence"
    fi
done

((matrix_passed)) || fail "matrix did not pass: $evidence/results.tsv"
if ((live)); then
    awk -F '\t' 'NR>1 {passed+=$2; total+=$3} END {printf "Image sub-tests passed: %d/%d\n", passed, total}' \
        "$evidence/image-subtests.tsv"
fi
