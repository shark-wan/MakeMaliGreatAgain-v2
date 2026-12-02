#!/usr/bin/env bash
set -uo pipefail

# Read-only dependency and static-evidence check for the optional OpenCL path.
# This script deliberately does not open /dev/mali0, create a Vulkan/OpenCL
# device, or run a GPU workload. A zero exit status means that the static
# dependencies are present; it does not mean that OpenCL is functional.

project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
failures=0

pass() {
    printf 'PASS  %s\n' "$*"
}

fail() {
    printf 'FAIL  %s\n' "$*"
    failures=$((failures + 1))
}

info() {
    printf 'INFO  %s\n' "$*"
}

value() {
    printf '      %s=%s\n' "$1" "$2"
}

printf '%s\n' 'OpenCL optional-path dependency baseline'
value project "$project"
value captured_utc "$(date -u +%FT%TZ)"
value kernel "$(uname -srm)"
value pid_namespace "$(readlink /proc/self/ns/pid 2>/dev/null || printf unknown)"
value pid1_namespace "$(readlink /proc/1/ns/pid 2>/dev/null || printf unknown)"
value pid1_comm "$(cat /proc/1/comm 2>/dev/null || printf unknown)"
value git_head "$(git -C "$project" rev-parse --short=12 HEAD 2>/dev/null || printf unknown)"
value git_branch "$(git -C "$project" branch --show-current 2>/dev/null || printf unknown)"
printf '\n%s\n' 'Dependencies'

clspv=$(command -v clspv 2>/dev/null || true)
if [[ -n $clspv ]]; then
    pass "clspv compiler: $clspv"
else
    fail 'clspv compiler: MISSING (required by clvk to translate OpenCL C to SPIR-V)'
fi

clvk_libraries=$(
    {
        ldconfig -p 2>/dev/null | awk '$1 ~ /^libclvk\.so/ {print $NF}'
        search_roots=()
        for directory in /usr/lib /usr/local/lib /opt; do
            [[ -d $directory ]] && search_roots+=("$directory")
        done
        if ((${#search_roots[@]} > 0)); then
            find "${search_roots[@]}" -xdev -maxdepth 4 \( -type f -o -type l \) \
                -name 'libclvk.so*' -print 2>/dev/null
        fi
    } | sort -u
)
if [[ -n $clvk_libraries ]]; then
    pass 'clvk runtime library found'
    while IFS= read -r library; do
        [[ -n $library ]] && value clvk_library "$library"
    done <<<"$clvk_libraries"
else
    fail 'clvk runtime library: MISSING (libclvk.so)'
fi

icd_directories=(/etc/OpenCL/vendors /usr/share/OpenCL/vendors /usr/local/share/OpenCL/vendors)
if [[ -n ${OCL_ICD_VENDORS:-} ]]; then
    if [[ -d ${OCL_ICD_VENDORS} ]]; then
        icd_directories+=("${OCL_ICD_VENDORS}")
    else
        info "OCL_ICD_VENDORS is set but is not a directory: ${OCL_ICD_VENDORS}"
    fi
fi

icd_files=()
for directory in "${icd_directories[@]}"; do
    [[ -d $directory ]] || continue
    for manifest in "$directory"/*; do
        [[ -f $manifest ]] && icd_files+=("$manifest")
    done
done

clvk_icd_entries=()
for manifest in "${icd_files[@]}"; do
    while IFS= read -r entry; do
        entry=${entry%%#*}
        entry=${entry#"${entry%%[![:space:]]*}"}
        entry=${entry%"${entry##*[![:space:]]}"}
        [[ -n $entry ]] || continue
        if [[ ${manifest,,} == *clvk* || ${entry,,} == *clvk* ]]; then
            clvk_icd_entries+=("$manifest -> $entry")
        fi
    done < <(sed 's/#.*//' "$manifest")
done

if ((${#clvk_icd_entries[@]} > 0)); then
    pass 'clvk OpenCL ICD manifest found'
    for entry in "${clvk_icd_entries[@]}"; do
        value clvk_icd "$entry"
    done
else
    fail 'clvk OpenCL ICD manifest: MISSING (no registered clvk vendor entry)'
fi

opencl_loader=$(ldconfig -p 2>/dev/null | awk '$1 == "libOpenCL.so.1" {print $NF; exit}')
if [[ -n $opencl_loader ]]; then
    pass 'OpenCL ICD loader found'
    value opencl_loader "$opencl_loader"
else
    fail 'OpenCL ICD loader: MISSING (libOpenCL.so.1)'
fi

if [[ -r /usr/include/CL/cl.h ]]; then
    pass 'OpenCL C headers found: /usr/include/CL/cl.h'
else
    fail 'OpenCL C headers: MISSING (/usr/include/CL/cl.h)'
fi

vulkan_loader=$(ldconfig -p 2>/dev/null | awk '$1 == "libvulkan.so.1" {print $NF; exit}')
if [[ -n $vulkan_loader ]]; then
    pass 'Vulkan loader found'
    value vulkan_loader "$vulkan_loader"
else
    fail 'Vulkan loader: MISSING (libvulkan.so.1)'
fi

vulkan_icd_count=0
for directory in /usr/share/vulkan/icd.d /usr/local/share/vulkan/icd.d /etc/vulkan/icd.d; do
    if [[ -d $directory ]]; then
        count=$(find "$directory" -maxdepth 1 -type f -name '*.json' -print 2>/dev/null | wc -l)
        vulkan_icd_count=$((vulkan_icd_count + count))
    fi
done
if ((vulkan_icd_count > 0)); then
    info "Vulkan ICD manifests visible: $vulkan_icd_count"
else
    fail 'Vulkan ICD manifests: MISSING'
fi

printf '\n%s\n' 'OpenCL platform visibility'
if command -v clinfo >/dev/null 2>&1; then
    platform_count=$(timeout -k 2s 10s clinfo --raw 2>/dev/null |
        awk '$1 == "#PLATFORMS" {print $2; exit}')
    if [[ -z ${platform_count:-} ]]; then
        fail 'clinfo did not report a platform count'
    elif ((platform_count == 0)); then
        fail 'clinfo platform count is 0 (loader is present but no vendor platform is usable)'
    else
        pass "clinfo reports $platform_count OpenCL platform(s) (runtime still unverified)"
    fi
    value opencl_platforms "${platform_count:-unknown}"
else
    fail 'clinfo: MISSING (cannot inspect OpenCL platform visibility)'
fi

printf '\n%s\n' 'Known kbase/PID-namespace boundary (static evidence only)'
if grep -q 'KBASE_IOCTL_SET_FLAGS.*ENOMEM' "$project/README.md" 2>/dev/null &&
    grep -q 'Failed to get pid pointer' "$project/RUNTIME-hostpid.md" 2>/dev/null &&
    grep -q 'Common context initialization failed error = -3' "$project/RUNTIME-hostpid.md" 2>/dev/null; then
    pass 'existing device evidence records nested-PID namespace SET_FLAGS ENOMEM and dmesg -3'
    info 'prior device A/B, not rerun here: nested PID namespace -> ENOMEM; host-PID path -> PanVK device passes'
    info 'sources: README.md device-boundary section and RUNTIME-hostpid.md host-PID contract'
else
    fail 'existing device evidence markers for the nested-PID SET_FLAGS ENOMEM boundary are incomplete'
fi
info 'this check did not issue KBASE_IOCTL_SET_FLAGS or open /dev/mali0'
if [[ "$(readlink /proc/self/ns/pid 2>/dev/null || true)" == "$(readlink /proc/1/ns/pid 2>/dev/null || true)" ]]; then
    info 'current process and PID 1 share a PID namespace; initial-vs-nested status is not inferred statically'
else
    info 'current process and PID 1 use different PID namespaces'
fi

printf '\n'
if ((failures > 0)); then
    printf 'RESULT=BLOCKED failures=%d runtime=NOT_RUN opencl=NOT_CLAIMED\n' "$failures"
    exit 1
fi
printf '%s\n' 'RESULT=DEPENDENCIES_READY runtime=NOT_RUN opencl=NOT_CLAIMED'
