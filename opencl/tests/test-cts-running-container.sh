#!/usr/bin/env bash
set -euo pipefail
if [[ ${0##*/} != adb ]]; then
    project=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
    export MOCK_DIR
    MOCK_DIR=$(mktemp -d)
    trap 'rm -rf -- "$MOCK_DIR"' EXIT
    install -m 0755 -- "$0" "$MOCK_DIR/adb"
    export PATH="$MOCK_DIR:$PATH" ANDROID_SERIAL=mmga-live-mock
    export OPENCL_TIMEOUT_SECONDS=8
    export MMGA_GPU_FAULT_STATE="$MOCK_DIR/quarantine"
    mkdir -- "$MOCK_DIR/bin"
    for name in $(awk '!/^#/ && !seen[$1]++ { print $1 }' "$project/opencl/cts-expanded-cases.tsv"); do
        install -m 0755 /bin/true "$MOCK_DIR/bin/$name"
    done
    for path in includeTestDirectory/testIncludeFile.h secondIncludeTestDirectory/testIncludeFile.h \
            spirv_bin/write_kernel.spv32 spirv_bin/write_kernel.spv64; do
        install -D -m 0644 /bin/true "$MOCK_DIR/bin/$path"
    done
    install -m 0755 /bin/true "$MOCK_DIR/vector-add"
    printf 'test_kernel_image_methods\t1Dbuffer\trequired\n' >"$MOCK_DIR/image.tsv"
    python3 -c 'import struct,sys; sys.stdout.buffer.write(struct.pack("<65536I", *(42*i+10 for i in range(65536))))' \
        >"$MOCK_DIR/vector-add.bin"
    for mode in pass bad-vector bad-image fault restart; do
        export MOCK_MODE=$mode
        args=()
        if [[ $mode != pass ]]; then args+=("$MOCK_DIR/image.tsv"); fi
        rm -rf -- "$MOCK_DIR/stage" "$MOCK_DIR/started" "$MOCK_DIR/stop" "$MOCK_DIR/restart" "$MOCK_DIR/cleanup"
        mkdir -- "$MOCK_DIR/stage"
        status=0
        output=$("$project/opencl/scripts/run-cts-rootfs.sh" --container Candidate \
            "$MOCK_DIR/bin" "$MOCK_DIR/vector-add" "${args[@]}" 2>&1) || status=$?
        printf '%s\n' "$output"
        case $mode in
            pass)
                [[ $status == 0 && $(wc -l <"$MOCK_DIR/started") == 21 ]]
                grep -Fxq 'Image sub-tests passed: 792/792' <<<"$output"
                ;;
            bad-vector)
                [[ $status == 1 && $(<"$MOCK_DIR/started") == vector-add ]]
                grep -Fq 'no CTS cases run' <<<"$output"
                ;;
            bad-image)
                [[ $status == 1 ]]
                grep -Fxq $'test_kernel_image_methods\t1Dbuffer\t0\tinvalid\trequired' <<<"$output"
                ;;
            fault)
                [[ $status == 1 && -e $MOCK_DIR/stop ]]
                grep -Fq 'kernel guard stopped the workload or found a fault' <<<"$output"
                ;;
            restart)
                [[ $status == 1 && $(<"$MOCK_DIR/started") == vector-add ]]
                grep -Fq 'running container changed' <<<"$output"
                ;;
        esac
        grep -Fxq android "$MOCK_DIR/cleanup"
        if [[ $mode != restart ]]; then grep -Fxq container "$MOCK_DIR/cleanup"; fi
    done
    printf '%s\n' 'Mock running-container CTS: readbacks, UID/GID, image counts, kernel guard and restart passed'
    exit 0
fi

[[ $1 == -s && $2 == mmga-live-mock ]] || exit 99
shift 2
boot=2ed7fe87-8930-45ed-82b3-e413bb2fb000
if [[ $1 == push ]]; then
    tar -xf "$3" -C "$MOCK_DIR/stage"
    bash -n "$MOCK_DIR/stage/run-case.sh"
    exit
fi
[[ $1 == shell && $2 == -n ]] || exit 98
shift 2
remote=$*
bash -n -c "$remote"
case $remote in
    'cat /proc/sys/kernel/random/boot_id') printf '%s\n' "$boot" ;;
    'id -u') printf '0\n' ;;
    *'--name=Candidate pid') printf '1001\n' ;;
    'readlink /proc/1/ns/pid') printf 'pid:[4026531836]\n' ;;
    awk*'/proc/1001/stat'*) printf '1234\n' ;;
    'cat /proc/sys/kernel/random/boot_id && dmesg') printf '%s\nhealthy mock kernel\n' "$boot" ;;
    'dmesg -W')
        until [[ $MOCK_MODE == fault ]] && grep -q test_ "$MOCK_DIR/started" 2>/dev/null; do sleep 0.05; done
        printf 'mali: GPU_SHAREABILITY_FAULT injected by offline test\n'
        exec sleep 30
        ;;
    *'mmga-cts.XXXXXX'*) printf '/data/local/tmp/mmga-cts.ABC123\n' ;;
    *"'/proc/1001/root/etc/passwd'"*) printf '9000 9000\n' ;;
    *"cat '/proc/1001/root/etc/OpenCL/vendors/mmga-clvk.icd'"*)
        printf '/usr/lib/aarch64-linux-gnu/mmga/libclvk.so\n' ;;
    *"cat '/proc/1001/root/usr/share/vulkan/icd.d/mmga-panvk.json'"*)
        printf '%s\n' '{"ICD":{"library_path":"/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu/libvulkan_panfrost.so"}}' ;;
    *"'/proc/1001/root/usr/bin/tar' -xf '/data/local/tmp/mmga-cts.ABC123/inputs.tar'"*)
        [[ $remote == *'chown 9000:9000 run'* ]]
        (cd "$MOCK_DIR/stage"; sha256sum -c inputs.sha256)
        ;;
    *'rm -rf -- '*'/proc/1001/root/var/tmp/'*)
        [[ ! -e $MOCK_DIR/restart ]] || exit 1
        printf 'container\n' >>"$MOCK_DIR/cleanup" ;;
    *'rm -rf -- '*'/data/local/tmp/mmga-cts.ABC123'*)
        printf 'android\n' >>"$MOCK_DIR/cleanup" ;;
    *'kill -TERM '*)
        touch "$MOCK_DIR/stop" ;;
    *'--target-pid 1001 '*)
        [[ $remote == *'--uid 9000 --gid 9000 --groups 786,1000'* ]]
        read -r inside seconds test name namespace prefix <<< "${remote##*/run-case.sh\' }"
        inside=${inside//\'/}
        test=${test//\'/}
        name=${name//\'/}
        prefix=${prefix//\'/}
        printf '%s\n' "$test" >>"$MOCK_DIR/started"
        if [[ $test == vector-add ]]; then
            printf '%s\n' OPENCL_PLATFORM=clvk 'OPENCL_DEVICE=Mali-G615 MC6' VECTOR_ADD_ITEMS=65536 VECTOR_ADD_RESULT=PASS
            exit 0
        fi
        if [[ $MOCK_MODE == fault ]]; then
            until [[ -e $MOCK_DIR/stop ]]; do sleep 0.05; done
            exit 143
        fi
        printf '%s\n' 'Compute Device Name = Mali-G615 MC6, Compute Device Vendor = ARM, Compute Device Version = OpenCL 3.0 CLVK on Vulkan 1.4'
        printf '{"cmd":"%s/%s","results":{"%s":"pass"}}\n' "$inside" "$test" "$name" >"$MOCK_DIR/$prefix.json"
        if [[ $test == test_kernel_image_methods ]]; then
            count=140
            if [[ $name == 1Dbuffer ]]; then count=92; fi
            if [[ $MOCK_MODE == bad-image ]]; then count=1; fi
            printf 'PASSED %s of %s sub-tests.\n' "$count" "$count"
        fi
        ;;
    *'cat '*'/run/vector-add.bin'*)
        if [[ $MOCK_MODE == bad-vector ]]; then printf 'invalid vector\n'; else cat "$MOCK_DIR/vector-add.bin"; fi
        if [[ $MOCK_MODE == restart ]]; then touch "$MOCK_DIR/restart"; fi
        ;;
    *'cat '*'/run/'*'.json'*)
        result=${remote##*/run/}
        cat "$MOCK_DIR/${result%%\'*}" ;;
    *' && { :; }')
        [[ ! -e $MOCK_DIR/restart ]] ;;
    *"test -c '/proc/1001/root/dev/mali0'"*|*"set -- '/proc/1001/root/etc/OpenCL/vendors/'"*|\
    *"cd '/proc/1001/root' && sha256sum"*|*"mkdir -m 0755 -- '/proc/1001/root/var/tmp/"*) ;;
    *) printf 'Unexpected mock ADB command %s\n' "$remote" >&2; exit 97 ;;
esac
