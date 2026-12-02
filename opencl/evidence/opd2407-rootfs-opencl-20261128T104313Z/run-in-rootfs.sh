#!/bin/bash
set -euo pipefail
root=$1
sample_dir=$2
# The parent starts this helper in a private mount namespace.
mount --bind /dev/mali0 "$root/dev/mali0"
mount --bind /dev/dma_heap "$root/dev/dma_heap"
mount --bind /proc "$root/proc"
exec chroot "$root" /usr/bin/setpriv --reuid 62000 --regid 62000 --groups 786 --no-new-privs \
    /usr/bin/env -i PATH=/usr/bin:/bin HOME="$sample_dir/run" XDG_RUNTIME_DIR="$sample_dir/run" \
    VK_DRIVER_FILES=/usr/share/vulkan/icd.d/mmga-panvk.json /bin/bash -c '
        set -eu
        /usr/bin/id
        printf "process_pid_namespace="; readlink /proc/self/ns/pid
        printf "mali_metadata="; stat -c "%a uid=%u gid=%g type=%F" /dev/mali0
        printf "default_opencl_manifest="; cat /etc/OpenCL/vendors/mmga-clvk.icd
        cd "$1/run"
        exec /usr/bin/timeout -k 3s 120s /usr/bin/env LD_DEBUG=libs LD_DEBUG_OUTPUT="$1/run/ld-debug" \
            "$1/vector-add" "$1/run/vector-add.bin"
    ' bash "$sample_dir"
