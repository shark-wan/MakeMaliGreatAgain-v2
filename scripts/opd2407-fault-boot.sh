#!/usr/bin/env bash

mmga_gpu_fault_pattern='GPU Fault 0x|CS_FATAL|CS_BUS_FAULT|GPU_SHAREABILITY_FAULT|MMU[ _-]FAULT|mali.*Unhandled Page fault|fatal.*CSF|CSF.*(bus fault|fault|timeout)|KCPU.*(timeout|timed out)|FENCE_(SIGNAL|WAIT).*(timeout|timed out)|kernel BUG|Internal error|(^|[^[:alnum:]_])Oops([^[:alnum:]_]|$)|Kernel panic|panic[[:space:]]*:[[:space:]]*not syncing'
mmga_gpu_guard_script=$(dirname -- "${BASH_SOURCE[0]}")/opd2407-gpu-guard.py
mmga_gpu_guard_pid=

mmga_require_gpu_boot() {
    local boot_id=${1-}
    if [[ ! $boot_id =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]]; then
        printf 'Could not identify Android boot.\n' >&2
        return 1
    fi

    # GPU faults may roll out of the kernel ring before the next preflight.
    case $boot_id in
        d85917d6-1484-4d6b-83e0-ee7ddb592f64|285d324a-9f52-4f80-b5e8-4aecbaf60208|e0f2c3c6-fcdc-4fbc-b8db-5de20aa3e96c|14c30348-d7b8-4e01-8227-7350ebe57bcb)
            printf 'Android boot %s is quarantined after a GPU shareability fault.\n' "$boot_id" >&2
            return 1
            ;;
    esac

    if [[ -e ${MMGA_GPU_FAULT_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/mmga/gpu-fault-boots}/$boot_id ]]; then
        printf 'Android boot %s is quarantined after a recorded GPU or kernel fault.\n' "$boot_id" >&2
        return 1
    fi
}

mmga_start_gpu_guard() {
    local serial=$1 expected_boot=$2 out=$3 attempt owner=$BASHPID
    mmga_require_gpu_boot "$expected_boot" || return 1
    [[ -d $out && ! -e $out/gpu-guard-ready && ! -e $out/gpu-guard-stop && ! -e $out/fault-first.txt ]] || return 1
    mmga_gpu_guard_out=$out
    python3 "$mmga_gpu_guard_script" "$owner" "$serial" "$expected_boot" "$out" \
        "$mmga_gpu_fault_pattern" >"$out/gpu-guard.log" 2>&1 &
    mmga_gpu_guard_pid=$!
    for ((attempt=0; attempt<200; attempt++)); do
        kill -0 "$mmga_gpu_guard_pid" 2>/dev/null || return 1
        if [[ -e $out/gpu-guard-ready ]]; then
            mmga_check_gpu_guard
            return
        fi
        sleep 0.05
    done
    printf 'GPU guard did not complete preflight. See %s/gpu-guard.log\n' "$out" >&2
    return 1
}

mmga_check_gpu_guard() {
    [[ -n $mmga_gpu_guard_pid && ! -e $mmga_gpu_guard_out/gpu-guard-failed ]] &&
        kill -0 "$mmga_gpu_guard_pid" 2>/dev/null
}

mmga_finish_gpu_guard() {
    [[ -n $mmga_gpu_guard_pid ]] || return 0
    : >"$mmga_gpu_guard_out/gpu-guard-stop"
    local status=0
    wait "$mmga_gpu_guard_pid" || status=$?
    mmga_gpu_guard_pid=
    return "$status"
}
