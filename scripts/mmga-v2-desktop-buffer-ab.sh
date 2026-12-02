#!/usr/bin/env bash
# Verify the running Ubuntu Anland desktop or switch its WSI transport for A/B tests.
set -euo pipefail

usage() {
    printf 'Usage: %s [--serial HOST:PORT_OR_USB_SERIAL] CONTAINER {apply-shm|apply-dmabuf|verify-shm|verify-dmabuf|verify-default|restore}\n' "${0##*/}"
}

serial=127.0.0.1:5555
if [[ ${1:-} == --serial && $# -ge 2 ]]; then
    serial=$2
    shift 2
fi
if [[ ${1:-} == --help ]]; then usage; exit; fi
if (( $# != 2 )) || [[ ! $1 =~ ^[[:alnum:]][[:alnum:]_-]*$ ]]; then
    usage >&2
    exit 2
fi
case $2 in apply-shm|apply-dmabuf|verify-shm|verify-dmabuf|verify-default|restore) ;; *) usage >&2; exit 2;; esac
container=$1 action=$2
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
if [[ $serial == *:* ]]; then timeout 8s adb connect "$serial" >&2; fi
adb=(adb -s "$serial" shell -T)
remote_uid=$(timeout 8s "${adb[@]}" 'id -u')
device() {
    local limit=$1 command=$2
    if [[ ${remote_uid%$'\r'} != 0 ]]; then command="su -c '$command'"; fi
    timeout -k 2s "$limit" "${adb[@]}" "$command"
}

if [[ $action != restore ]]; then
    model=$(device 8s 'getprop ro.product.model')
    [[ ${model%$'\r'} == OPD2407 ]] || { printf 'This A/B test is qualified only for OPD2407.\n' >&2; exit 1; }
fi
if [[ $action == apply-dmabuf || $action == verify-default ]]; then
    note=$(device 8s '[ "$(cat /sys/module/mmga_mali_pidns/parameters/active)" = Y ] && sha256sum /sys/module/mmga_mali_pidns/notes/.note.gnu.build-id')
    [[ ${note%% *} == 33896046f680adbb3d2df6d08ce7decb939d846d54fc0c207a20cf4061b3f9ea ]] || {
        printf 'Expected the active OPD2407 release Kbase adapter.\n' >&2
        exit 1
    }
fi
cli=$(device 8s 'test ! -x /data/local/Droidspaces/bin/droidspaces || echo /data/local/Droidspaces/bin/droidspaces')
if [[ -z $cli ]]; then
    cli=$(device 8s 'test ! -x /data/local/droidspaces/bin/droidspaces || echo /data/local/droidspaces/bin/droidspaces')
fi
case $cli in
    /data/local/Droidspaces/bin/droidspaces|/data/local/droidspaces/bin/droidspaces) ;;
    *) printf 'Droidspaces CLI unavailable.\n' >&2; exit 1;;
esac

{
    cat "$repo/scripts/mmga-v2-desktop-buffer-ab.py"
    printf '\n\nmain(r"""\n'
    cat "$repo/perf/display/glx-readback.py"
    printf '\n""")\n'
} | device 95s "$cli --name=$container --user=root --stdin run -- /usr/bin/python3 - $action"
