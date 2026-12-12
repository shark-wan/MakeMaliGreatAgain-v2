#!/usr/bin/env bash
# Select the exact same shader variant for the build and both runners.
mmga_compute_variant() {
    local workload=${MMGA_COMPUTE_WORKLOAD:-recurrence}
    local recurrence=${MMGA_COMPUTE_RECURRENCE:-affine}
    local local_size=${MMGA_RECURRENCE_LOCAL_SIZE:-4}
    build=${MMGA_PERF_OUTPUT_DIR:-$project/build/perf}
    compute_options=()
    compute_source=compute_recurrence.comp
    case $recurrence in
        affine|nonlinear) ;;
        *) echo 'MMGA_COMPUTE_RECURRENCE must be affine or nonlinear' >&2; exit 2 ;;
    esac
    case $workload in
        recurrence) [[ $recurrence == affine ]] || workload=nonlinear ;;
        nonlinear|vector-add) ;;
        *) echo 'MMGA_COMPUTE_WORKLOAD must be recurrence, nonlinear or vector-add' >&2; exit 2 ;;
    esac
    if [[ $workload != recurrence ]]; then build+=/$workload; fi
    case $workload in
        nonlinear) compute_options=(-DMMGA_COMPUTE_NONLINEAR=1) ;;
        vector-add)
            compute_source=compute_vector_add.comp
            compute_options=(-DMMGA_COMPUTE_VECTOR_ADD=1)
            ;;
    esac
    case $local_size in
        4) ;;
        16|32|64|128)
            if [[ $workload == vector-add ]]; then
                echo 'MMGA_RECURRENCE_LOCAL_SIZE only applies to the recurrence workload' >&2
                exit 2
            fi
            build+=/local-$local_size
            compute_options+=("-DMMGA_RECURRENCE_LOCAL_SIZE=$local_size")
            ;;
        *) echo 'MMGA_RECURRENCE_LOCAL_SIZE must be 4, 16, 32, 64, or 128' >&2; exit 2 ;;
    esac
    case ${MMGA_RECURRENCE_UNROLL:-1} in
        1) ;;
        8)
            if [[ $workload != recurrence ]]; then
                echo 'MMGA_RECURRENCE_UNROLL=8 requires the affine recurrence workload' >&2
                exit 2
            fi
            build+=/unroll-8
            compute_options+=(-DMMGA_COMPUTE_UNROLL8=1)
            ;;
        *) echo 'MMGA_RECURRENCE_UNROLL must be 1 or 8' >&2; exit 2 ;;
    esac
}

mmga_compute_run() {
    local runner=${0##*/} dispatches=${MMGA_COMPUTE_DISPATCHES:-1}
    local barrier=${MMGA_COMPUTE_BARRIER:-none} memory_type=${MMGA_COMPUTE_MEMORY_TYPE:-}
    adb_serial=${ANDROID_SERIAL:-127.0.0.1:5555}
    frames=${MMGA_FRAMES:-10}
    warmup=${MMGA_WARMUP:-2}
    timestamps=${MMGA_TIMESTAMPS:-broad}
    [[ ${MMGA_GPU_SLOT_ACK:-0} == 1 ]] ||
        { echo "${runner%.sh}: GPU run refused without MMGA_GPU_SLOT_ACK=1" >&2; exit 1; }
    case $timestamps in
        broad|compute|per-dispatch|off) ;;
        *) echo "${runner%.sh}: invalid MMGA_TIMESTAMPS" >&2; exit 1 ;;
    esac
    case $barrier in
        none|execution|memory) ;;
        *) echo "${runner%.sh}: invalid MMGA_COMPUTE_BARRIER" >&2; exit 1 ;;
    esac
    [[ $frames =~ ^[0-9]+$ && $warmup =~ ^[0-9]+$ ]] ||
        { echo "${runner%.sh}: invalid frame count" >&2; exit 1; }
    [[ $dispatches =~ ^[1-9][0-9]?$ && ( -z $memory_type || $memory_type =~ ^[0-9]{1,2}$ ) ]] ||
        { echo "${runner%.sh}: invalid dispatch count or memory type" >&2; exit 1; }
    mmga_compute_variant
    options="--dispatches $dispatches --list-memory --barrier $barrier"
    if [[ -n $memory_type ]]; then options+=" --memory-type $memory_type"; fi
}
