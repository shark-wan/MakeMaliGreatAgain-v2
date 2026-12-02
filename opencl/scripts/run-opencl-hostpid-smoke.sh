#!/usr/bin/env bash
set -euo pipefail
umask 022

project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
source "$project/scripts/opd2407-fault-boot.sh"
serial=${ANDROID_SERIAL:-}
container=${DROIDSPACES_CONTAINER:-Debian}
target_pid=${DROIDSPACES_TARGET_PID:-}
uid=${MMGA_TEST_UID:-62000}
gid=${MMGA_TEST_GID:-62000}
groups=${MMGA_TEST_GROUPS:-786}
stage_dir=${MMGA_OPENCL_STAGE:-"$project/build/opencl/stage"}
panvk_stage=${PANVK_STAGE:-}
wayland_lib=${WAYLAND_LIB:-}
timeout_seconds=${OPENCL_TIMEOUT_SECONDS:-180}

fail() { printf 'run-opencl-hostpid-smoke: %s\n' "$*" >&2; exit 1; }
[[ $uid =~ ^[0-9]+$ && $gid =~ ^[0-9]+$ ]] || fail 'UID and GID must be numeric'
[[ $timeout_seconds =~ ^[1-9][0-9]*$ ]] || fail 'OPENCL_TIMEOUT_SECONDS must be positive'
[[ -r $stage_dir/libOpenCL.so.1 ]] || fail "missing staged clvk library: $stage_dir/libOpenCL.so.1"
[[ -r $panvk_stage/usr/lib/aarch64-linux-gnu/libvulkan_panfrost.so ]] || \
    fail 'set PANVK_STAGE to a built Mesa staging directory'
[[ -d $wayland_lib ]] || fail 'set WAYLAND_LIB to the pinned Wayland prefix lib directory'
command -v adb >/dev/null || fail 'adb is required'
command -v sha256sum >/dev/null || fail 'sha256sum is required'

export ADB_SERVER_SOCKET=${ADB_SERVER_SOCKET:-tcp:127.0.0.1:5037}
if [[ -z $serial ]]; then
    mapfile -t devices < <(adb devices | awk '$2 == "device" {print $1}')
    (("${#devices[@]}" == 1)) || fail "set ANDROID_SERIAL; found ${#devices[@]} connected devices"
    serial=${devices[0]}
fi
adb_cmd=(adb -s "$serial")
boot_id=$("${adb_cmd[@]}" shell -n cat /proc/sys/kernel/random/boot_id | tr -d '\r') || fail 'could not read Android boot'
mmga_require_gpu_boot "$boot_id" || exit 1

if [[ -z $target_pid ]]; then
    [[ $container =~ ^[[:alnum:]_.-]+$ ]] || fail "invalid container name"
    target_pid=$("${adb_cmd[@]}" shell su -c "/data/local/Droidspaces/bin/droidspaces --name=$container pid" 2>/dev/null | tr -d '\r')
fi
[[ $target_pid =~ ^[0-9]+$ ]] || fail "could not resolve '$container' init PID"

stamp=$(date -u +%Y%m%dT%H%M%SZ)
runtime_dir=$(mktemp -d "/tmp/mmga-opencl-runtime-$stamp.XXXXXXXX")
evidence_dir="$project/build/opencl/smoke-evidence/opd2407-opencl-smoke-$stamp"
launcher="$project/build/runtime/mmga-hostpid-exec"
sample="$runtime_dir/bin/vector-add"
output="$runtime_dir/run/vector-add.bin"
mkdir -p "$runtime_dir/run" "$runtime_dir/OpenCL/vendors" "$runtime_dir/OpenCL/empty" \
    "$runtime_dir/lib" "$evidence_dir" \
    "$(dirname -- "$launcher")" "$(dirname -- "$sample")"

cc -O2 -Wall -Wextra -Werror -static \
    -o "$launcher" "$project/scripts/mmga-hostpid-exec.c"
cc -std=c11 -DCL_TARGET_OPENCL_VERSION=120 -O2 -Wall -Wextra -Werror \
    "$project/opencl/tests/vector-add.c" -o "$sample" -lOpenCL

runtime_lib="$runtime_dir/lib"
panvk_lib="$panvk_stage/usr/lib/aarch64-linux-gnu"
panvk_icd="$runtime_dir/panvk.json"

stage_library() {
    local source=$1
    local destination=$2
    local mode
    mode=$(stat -Lc %a "$source")
    if [[ $mode != *[4567] ]]; then
        install -m 0644 "$source" "$destination"
    elif ! ln -L "$source" "$destination" 2>/dev/null; then
        cp -L --reflink=auto "$source" "$destination"
    fi
}

# Do not put a libOpenCL.so.1 alias in LD_LIBRARY_PATH: that would
# bypass the system ICD loader linked by the sample.
vendor_dso="$runtime_lib/libclvk.so"
stage_library "$stage_dir/libOpenCL.so.1" "$vendor_dso"
stage_library "$panvk_lib/libvulkan_panfrost.so" "$runtime_lib/libvulkan_panfrost.so"
for wayland_file in "$wayland_lib"/libwayland-client.so*; do
    [[ -e $wayland_file ]] || continue
    stage_library "$wayland_file" "$runtime_lib/${wayland_file##*/}"
done

cat > "$panvk_icd" <<JSON
{"file_format_version":"1.0.0","ICD":{"library_path":"$runtime_lib/libvulkan_panfrost.so","api_version":"1.4.0"}}
JSON
printf '%s\n' "$vendor_dso" > "$runtime_dir/OpenCL/vendors/mmga-clvk.icd"
chmod 0755 "$runtime_dir"
chmod 0700 "$runtime_dir/run"
chown "$uid:$gid" "$runtime_dir/run"

loader=$(env -i PATH=/usr/bin:/bin LD_LIBRARY_PATH="$runtime_lib" ldd "$sample" |
    awk '$1 == "libOpenCL.so.1" && $2 == "=>" && $3 ~ /^\// {print $3}')
[[ -n $loader && $loader != "$runtime_lib/"* && ! $loader -ef $vendor_dso ]] ||
    fail 'the sample must resolve the system OpenCL ICD loader, not the clvk vendor DSO'
loader_owner=$(dpkg-query -S "$(readlink -f "$loader")")
[[ $loader_owner == ocl-icd-libopencl1:* ]] || fail "unexpected OpenCL loader: $loader_owner"
printf 'opencl_loader=%s\nopencl_loader_owner=%s\nclvk_vendor=%s\n' \
    "$loader" "$loader_owner" "$vendor_dso" > "$evidence_dir/loader-link.txt"
if env -i PATH=/usr/bin:/bin LD_LIBRARY_PATH="$runtime_lib" \
    VK_DRIVER_FILES=/dev/null OCL_ICD_VENDORS="$runtime_dir/OpenCL/empty" \
    "$sample" "$output" > "$evidence_dir/empty-icd.txt" 2>&1; then
    fail 'empty ICD vendor directory unexpectedly returned an OpenCL platform'
fi
grep -Fxq 'OPENCL_ERROR operation=clGetPlatformIDs(count) code=-1001' "$evidence_dir/empty-icd.txt" ||
    fail 'empty ICD control did not report CL_PLATFORM_NOT_FOUND_KHR'

{
    printf 'captured_utc=%s\n' "$(date -u +%FT%TZ)"
    printf 'container=%s target_pid=%s uid=%s gid=%s groups=%s\n' \
        "$container" "$target_pid" "$uid" "$gid" "$groups"
    printf 'adb_server_socket=%s serial=%s\n' "$ADB_SERVER_SOCKET" "$serial"
    printf 'android_boot_id=%s\n' "$boot_id"
    printf 'panvk_icd_sha256=%s\n' "$(sha256sum "$panvk_lib/libvulkan_panfrost.so" | awk '{print $1}')"
    printf 'clvk_library_sha256=%s\n' "$(sha256sum "$stage_dir/libOpenCL.so.1" | awk '{print $1}')"
    printf 'sample_sha256=%s\n' "$(sha256sum "$sample" | awk '{print $1}')"
    printf 'kernel_uptime='; "${adb_cmd[@]}" shell su -c 'cat /proc/uptime' | tr -d '\r'
} | tee "$evidence_dir/preflight.txt"

fault_pattern='CS_FATAL|CS_BUS_FAULT|GPU_SHAREABILITY_FAULT|fatal.*CSF|CSF.*(bus fault|fault|timeout)|KCPU.*(timeout|timed out)|FENCE_(SIGNAL|WAIT).*(timeout|timed out)|kernel BUG|Internal error'
scan_kernel_faults() {
    local snapshot
    snapshot=$("${adb_cmd[@]}" shell -n su -c 'cat /proc/sys/kernel/random/boot_id && dmesg') || return 1
    [[ $snapshot == "$boot_id"$'\n'* && -n ${snapshot#*$'\n'} ]] || return 1
    grep -Ei "$fault_pattern" <<< "${snapshot#*$'\n'}" || [[ $? == 1 ]]
}
scan_kernel_faults > "$evidence_dir/preexisting-kernel-faults.txt" ||
    fail 'could not read the kernel log; no workload was run'
if [[ -s $evidence_dir/preexisting-kernel-faults.txt ]]; then
    fail "pre-existing GPU/kernel fault markers are present; no workload was run: $evidence_dir"
fi

# Toybox -W emits only new messages. Android's dmesg timestamps do not
# share the /proc/uptime clock on this device; do not compare the two.
"${adb_cmd[@]}" shell -n su -c 'dmesg -W' > "$evidence_dir/kernel-live.log" 2>&1 &
watcher_pid=$!
cleanup_watcher() {
    kill "$watcher_pid" 2>/dev/null || true
    wait "$watcher_pid" 2>/dev/null || true
}
trap cleanup_watcher EXIT
sleep 1
if ! kill -0 "$watcher_pid" 2>/dev/null || grep -Eqi '^dmesg: (invalid option|unrecognized option|not permitted|permission denied)' \
    "$evidence_dir/kernel-live.log"; then
    fail 'could not start a read-only kernel log watcher; no GPU workload was run'
fi

adb_launcher="/data/local/tmp/${runtime_dir##*/}"
"${adb_cmd[@]}" push "$launcher" "$adb_launcher" >/dev/null
"${adb_cmd[@]}" shell "chmod 755 $adb_launcher" >/dev/null
command_line="$adb_launcher --target-pid $target_pid --uid $uid --gid $gid --groups $groups --chdir $runtime_dir/run -- /usr/bin/timeout -k 3s ${timeout_seconds}s /usr/bin/env -i PATH=/usr/bin:/bin HOME=$runtime_dir/run XDG_RUNTIME_DIR=$runtime_dir/run OCL_ICD_VENDORS=$runtime_dir/OpenCL/vendors VK_DRIVER_FILES=$panvk_icd LD_LIBRARY_PATH=$runtime_lib LD_DEBUG=libs LD_DEBUG_OUTPUT=$runtime_dir/run/ld-debug $sample $output"
printf 'hostpid_command=%s\n' "$command_line" | tee "$evidence_dir/run-command.txt"

set +e
"${adb_cmd[@]}" shell -n su -c "$command_line" 2>&1 | tee "$evidence_dir/opencl-run.log"
run_status=${PIPESTATUS[0]}
set -e
sleep 1
watcher_status=0
kill -0 "$watcher_pid" 2>/dev/null || watcher_status=$?
cleanup_watcher
trap - EXIT

scan_kernel_faults > "$evidence_dir/post-run-kernel-faults.txt" ||
    fail 'could not read the post-run kernel log; result is unverified'
if [[ -s $evidence_dir/post-run-kernel-faults.txt ]] ||
    grep -Eqi "$fault_pattern" "$evidence_dir/kernel-live.log"; then
    printf 'run_exit=%s\nGPU_KERNEL_FAULT=DETECTED\n' "$run_status" | tee "$evidence_dir/result.txt"
    fail "kernel fault marker detected; stop all further GPU tests: $evidence_dir"
fi
((watcher_status == 0)) || fail 'kernel log watcher stopped during the test'

if ((run_status != 0)); then
    printf 'run_exit=%s\n' "$run_status" | tee "$evidence_dir/result.txt"
    fail "OpenCL host-PID run failed (exit $run_status); evidence: $evidence_dir"
fi
if ! grep -q '^VECTOR_ADD_RESULT=PASS$' "$evidence_dir/opencl-run.log"; then
    printf 'run_exit=0\nmarker=missing\n' | tee "$evidence_dir/result.txt"
    fail "OpenCL sample did not report PASS; evidence: $evidence_dir"
fi
if ! grep -qx 'OPENCL_PLATFORM=clvk' "$evidence_dir/opencl-run.log" ||
    ! grep -qx 'OPENCL_DEVICE=Mali-G615 MC6' "$evidence_dir/opencl-run.log"; then
    fail "unexpected OpenCL platform or GPU: $evidence_dir"
fi
awk '/calling init:/ && ($NF ~ /\/libOpenCL[.]so[.]1$/ || $NF ~ /\/libclvk[.]so$/) {
    print $NF
}' "$runtime_dir/run"/ld-debug.* > "$evidence_dir/loader-runtime.txt"
mapfile -t loaded < "$evidence_dir/loader-runtime.txt"
((${#loaded[@]} == 2)) && [[ ${loaded[0]} -ef $loader && ${loaded[1]} == "$vendor_dso" ]] ||
    fail "runtime linker did not load the system ICD loader followed by clvk: $evidence_dir"

[[ -s $output ]] || fail "OpenCL output file is missing: $output"

python3 - "$output" <<'PY' | tee "$evidence_dir/output-check.txt"
import hashlib
import pathlib
import struct
import sys

count = 65536
expected = b"".join(
    struct.pack("<I", (index * 13 + 7) + (index * 29 + 3))
    for index in range(count)
)
actual = pathlib.Path(sys.argv[1]).read_bytes()
if actual != expected:
    raise SystemExit(f"OUTPUT_HASH_CHECK=FAIL bytes={len(actual)} expected={len(expected)}")
print(f"OUTPUT_ITEMS={count}")
print(f"OUTPUT_BYTES={len(actual)}")
print(f"OUTPUT_SHA256={hashlib.sha256(actual).hexdigest()}")
print("OUTPUT_HASH_CHECK=PASS")
PY

printf 'run_exit=0\nICD_LOADER_DISPATCH=PASS\nVECTOR_ADD_RESULT=PASS\nOUTPUT_HASH_CHECK=PASS\nGPU_KERNEL_FAULT=NOT_DETECTED\n' \
    | tee "$evidence_dir/result.txt"
(cd "$evidence_dir" && sha256sum -- *.log *.txt > SHA256SUMS)
printf 'evidence_dir=%s\n' "$evidence_dir"
