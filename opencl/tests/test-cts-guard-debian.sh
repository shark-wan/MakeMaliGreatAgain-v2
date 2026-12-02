#!/usr/bin/env bash
set -euo pipefail
if [[ ${0##*/} != adb ]]; then
    [[ $# == 2 ]] || { printf 'usage: %s VERIFY_DIR CTS_BIN_DIR\n' "$0" >&2; exit 64; }
    project=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
    export MOCK_DIR
    MOCK_DIR=$(mktemp -d)
    trap 'rm -rf -- "$MOCK_DIR"' EXIT
    install -m 0755 -- "$0" "$MOCK_DIR/adb"
    export PATH="$MOCK_DIR:$PATH" DROIDSPACES_CONTAINER=Debian
    export ANDROID_SERIAL=mmga-offline-mock OPENCL_TIMEOUT_SECONDS=8
    [[ $(command -v adb) == "$MOCK_DIR/adb" ]]
    for boot in d85917d6-1484-4d6b-83e0-ee7ddb592f64 285d324a-9f52-4f80-b5e8-4aecbaf60208 invalid ''; do
        status=0
        : > "$MOCK_DIR/adb-calls"
        output=$(MOCK_BOOT_ID=$boot "$project/opencl/scripts/run-cts-rootfs.sh" "$@" 2>&1) || status=$?
        [[ $status == 1 && ! -e $MOCK_DIR/started && ! -e $MOCK_DIR/stop-requested ]]
        [[ $(<"$MOCK_DIR/adb-calls") == 'shell -n cat /proc/sys/kernel/random/boot_id' ]]
        case $boot in
            invalid|'') grep -Fxq 'Could not identify Android boot.' <<< "$output" ;;
            *) grep -Fxq "Android boot $boot is quarantined after a GPU shareability fault." <<< "$output" ;;
        esac
    done
    printf '%s\n' 'Mock ADB guard: quarantined and unidentified boots rejected before staging'
    status=0
    output=$("$project/opencl/scripts/run-cts-rootfs.sh" "$@" 2>&1) || status=$?
    printf '%s\n' "$output"
    [[ $status == 1 && -f $MOCK_DIR/stop-requested &&
       $(<"$MOCK_DIR/started") == test_printf/int ]]
    grep -Fq 'kernel guard stopped the workload or found a fault; no further GPU tests' <<< "$output"
    grep -Fxq $'test_printf\tint\t143\tinterrupted\trequired' <<< "$output"
    printf '%s\n' 'Mock ADB guard: stop requested for test_printf/int; no second case launched'
    exit 0
fi

# The runner uses only this ADB substitute; none of these commands reaches Android.
boot=${MOCK_BOOT_ID-2ed7fe87-8930-45ed-82b3-e413bb2fb000}
[[ $1 == -s && $2 == mmga-offline-mock ]] || exit 99
shift 2
printf '%s\n' "$*" >> "$MOCK_DIR/adb-calls"
case "$1 $2" in
    'push '*) ;;
    'shell -n')
        case "$3 $4" in
            'cat /proc/sys/kernel/random/boot_id') printf '%s\n' "$boot" ;;
            'chmod 755'|'rm -f') ;;
            'su -c')
                case "$5" in
                    *'--name=Debian pid') printf '1001\n' ;;
                    'readlink /proc/1/ns/pid') printf 'pid:[4026531836]\n' ;;
                    'cat /proc/sys/kernel/random/boot_id && dmesg')
                        printf '%s\n[0.000001] healthy mock baseline\n' "$boot"
                        ;;
                    'dmesg -W')
                        until [[ -s $MOCK_DIR/started ]]; do sleep 0.05; done
                        printf '[100.001337] mali: GPU_SHAREABILITY_FAULT injected by offline test\n'
                        exec sleep 30
                        ;;
                    *'kill -TERM '*)
                        touch "$MOCK_DIR/stop-requested"
                        ;;
                    *) exit 98 ;;
                esac
                ;;
            *) exit 97 ;;
        esac
        ;;
    'shell -T')
        read -r root inside seconds test_name case_name namespace prefix <<< "${5##* -s -- }"
        grep -Fq 'exec /usr/bin/timeout' </dev/stdin || exit 96
        printf '%s\n' "$$" > "$root$inside/run/$prefix.pid"
        printf '%s\n' "$test_name/$case_name" >> "$MOCK_DIR/started"
        for ((attempt = 0; attempt < 100; ++attempt)); do
            [[ -e $MOCK_DIR/stop-requested ]] && exit 143
            sleep 0.05
        done
        exit 95
        ;;
    *) exit 94 ;;
esac
