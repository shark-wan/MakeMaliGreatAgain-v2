#!/usr/bin/env bash
# Check a running UI-imported rootfs through the normal Droidspaces entry point.
set -euo pipefail

usage() {
    printf 'Usage: %s ADB_SERIAL EXPECTED_BOOT_ID CONTAINER_NAME NEW_OUTPUT_DIR\n' "$0" >&2
    printf '  [--profile base|panel]\n' >&2
    printf '  [--dns-host HOST] [--https-url HTTPS_URL] [--local-url HTTP_OR_HTTPS_URL]\n' >&2
    printf '  [--android-share RELATIVE_SINGLE_FOLDER]\n' >&2
    exit 2
}

[[ $# -ge 4 ]] || usage
serial=$1
boot=$2
container=$3
out=$4
shift 4
dns_host=deb.debian.org
https_url=https://deb.debian.org/debian/dists/trixie/Release
local_url=
android_share=
profile=base
while (( $# )); do
    [[ $# -ge 2 ]] || usage
    case $1 in
        --profile)
            case $2 in base|panel) profile=$2 ;; *) usage ;; esac
            ;;
        --dns-host) dns_host=$2 ;;
        --https-url) https_url=$2 ;;
        --local-url) local_url=$2 ;;
        --android-share)
            [[ $2 =~ ^[A-Za-z0-9._\ -]+$ && $2 != . && $2 != .. ]] || usage
            android_share=$2
            ;;
        *) usage ;;
    esac
    shift 2
done
[[ -n $serial && $boot =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] || usage
[[ $container =~ ^[[:alnum:]][[:alnum:]_-]*$ ]] || usage
[[ $dns_host =~ ^[[:alnum:]][[:alnum:].-]*[.][[:alpha:]][[:alnum:]-]*$ ]] || usage
# Values are passed to a POSIX shell. Avoid credentials, fragments and queries.
url_pattern='^https?://[][A-Za-z0-9._:%/-]+$'
[[ $https_url == https://* && $https_url =~ $url_pattern ]] || usage
[[ -z $local_url || $local_url =~ $url_pattern ]] || usage

mkdir -- "$out"
report=$out/results.tsv
printf 'check\tstatus\tdetail\n' >"$report"
result=0
cli=/data/local/Droidspaces/bin/droidspaces
nonce=$(</proc/sys/kernel/random/uuid)
android_storage=/storage/emulated/0/Download
guest_storage=$android_storage
guest_mount=/storage/emulated/0
if [[ -n $android_share ]]; then
    android_storage+=/$android_share
    guest_storage=/mnt/mmga-share
    guest_mount=$guest_storage
fi
android_marker_name=mmga-kde-smoke-$nonce-android.txt
guest_marker_name=mmga-kde-smoke-$nonce-debian.txt
android_marker=$android_storage/$android_marker_name
guest_read_marker=$guest_storage/$android_marker_name
guest_marker=$guest_storage/$guest_marker_name
android_read_marker=$android_storage/$guest_marker_name
android_marker_ready=0
guest_probe_started=0
desktop_identity_expected=

record() { printf '%s\t%s\t%s\n' "$1" "$2" "${3:-}" >>"$report"; }

device() {
    local limit=$1 command=$2
    timeout -k 2s "$limit" adb -s "$serial" shell -T \
        "test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot' || exit 65
        $command"
}

finish() {
    local status=$?
    trap - EXIT
    if (( guest_probe_started )); then
        if device 10s "$cli --name=$container --user=mmga run /bin/rm -f -- '$guest_marker'" >/dev/null 2>&1; then
            record android_storage_guest_cleanup PASS
        else
            record android_storage_guest_cleanup FAIL
            status=1
        fi
    fi
    if (( android_marker_ready )); then
        if device 10s "rm -- '$android_marker'" >/dev/null 2>&1; then
            record android_marker_cleanup PASS
        else
            record android_marker_cleanup FAIL
            status=1
        fi
    fi
    if (( status == 0 )); then
        record result PASS
    else
        record result FAIL
    fi
    printf 'Evidence: %s\n' "$report"
    exit "$status"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

guest() {
    local limit=$1 user=$2 output status=0
    output=$(device "$limit" "$cli --name=$container --user=$user --stdin run -- \
        /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C /bin/sh -s -- \
        '$dns_host' '$https_url' '$local_url' '$nonce' '$guest_read_marker' '$guest_marker' \
        '$guest_mount' '$desktop_identity_expected' '$profile'" 2>/dev/null) || status=$?
    printf '%s\n' "$output" | awk -F '\t' '
        NF == 4 && $1 == "MMGA" && $2 ~ /^[a-z0-9_]+$/ &&
        $3 ~ /^(PASS|FAIL|INFO|SKIP)$/ && $4 ~ /^[a-zA-Z0-9 .:,_+~\/-]*$/ {
            printf "%s\t%s\t%s\n", $2, $3, $4
        }' >>"$report"
    if (( status )); then
        record "probe_$user" FAIL "exit=$status"
        result=1
    fi
}

if ! state=$(device 10s "test \"\$(id -u)\" = 0 && getenforce" 2>/dev/null); then
    record android_adb_root FAIL
    exit 1
fi
case $state in
    Enforcing|Permissive) record android_adb_root PASS "$state" ;;
    *) record android_adb_root FAIL; exit 1 ;;
esac

if device 10s "umask 022; set -C; printf '%s\n' '$nonce' > '$android_marker'" >/dev/null 2>&1; then
    android_marker_ready=1
    record android_marker_setup PASS
else
    record android_marker_setup FAIL
    result=1
fi

guest 130s root <<'GUEST_ROOT'
set -u
failed=0
record() { printf 'MMGA\t%s\t%s\t%s\n' "$1" "$2" "${3:-}"; }
check() {
    name=$1
    shift
    if "$@" >/dev/null 2>&1; then
        record "$name" PASS
    else
        record "$name" FAIL
        failed=1
    fi
}

check root_identity test "$(id -u)" = 0
if desktop_uid=$(id -u mmga) && desktop_gid=$(id -g mmga) &&
    [ "$desktop_uid" -gt 0 ] && [ "$desktop_gid" -gt 0 ]; then
    record desktop_identity_expected PASS "$desktop_uid:$desktop_gid"
else
    record desktop_identity_expected FAIL
    failed=1
fi
. /etc/os-release
check debian_13 test "${ID:-}:${VERSION_ID:-}" = debian:13
check arm64 test "$(dpkg --print-architecture):$(uname -m)" = arm64:aarch64
check root_dns timeout 12s getent ahostsv4 "$1"
check android_storage_root_visibility test "$(cat "$5" 2>/dev/null)" = "$4"
check systemd_pid1 grep -qx systemd /proc/1/comm
system_state=$(systemctl is-system-running 2>/dev/null)
case $system_state in
    initializing|starting|running|degraded|maintenance|stopping|offline|unknown)
        record systemd_state INFO "$system_state" ;;
    *) record systemd_state INFO unknown ;;
esac
for unit in basic.target multi-user.target dbus.service; do
    check "systemd_$(printf '%s' "$unit" | tr '.-' '__')" systemctl is-active --quiet "$unit"
done

config=/run/droidspaces/container.config
config_value() { sed -n "s/^$1=//p" "$config"; }
net=$(config_value net_mode)
case $net in
    nat|host|gateway|macvlan) record network_mode PASS "$net" ;;
    *) record network_mode FAIL; failed=1 ;;
esac
if [ "$9" = panel ]; then
    check container_gpu_mode_disabled test "$(config_value enable_gpu_mode)" = 0
    check container_hardware_access test "$(config_value enable_hw_access)" = 1
    check container_host_network test "$net" = host
    check container_full_privilege test "$(config_value privileged)" = full
    check container_anland test "$(config_value enable_anland)" = 1
    check container_sandboxing test "$(config_value allow_sandboxing)" = 1
    check panel_broker_socket test -S /run/display.sock
    check panel_desktop_service systemctl is-active --quiet mmga-droidspaces-desktop.service
    check panel_wayland_socket test -S /run/mmga-droidspaces-desktop/wayland/wayland-0
else
    check container_gpu test "$(config_value enable_gpu_mode)" = 1
fi
check container_android_storage test "$(config_value enable_android_storage)" = 1
for key in enable_hw_access enable_anland allow_sandboxing selinux_permissive; do
    value=$(config_value "$key")
    case $value in
        0|1) record "config_$key" INFO "$value" ;;
        *) record "config_$key" INFO unset ;;
    esac
done
privileged=$(config_value privileged)
case $privileged in
    ''|none|full|nomask|nocaps|noseccomp|shared) record config_privileged INFO "${privileged:-unset}" ;;
    *,*) record config_privileged INFO multiple ;;
    *) record config_privileged INFO unknown ;;
esac

for package in mmga-mesa-wayland mmga-clvk mmga-vaapi; do
    package_name=$(printf '%s' "$package" | tr '-' '_')
    if version=$(dpkg-query -W -f='${Version}' "$package" 2>/dev/null) && [ -n "$version" ]; then
        record "$package_name" INFO "$version"
    fi
    check "package_$package_name" test "$(dpkg-query -W -f='${Status}' "$package" 2>/dev/null)" = 'install ok installed'
done
if capability=$(getcap /usr/bin/kwin_wayland 2>/dev/null); then
    case $capability in
        */kwin_wayland\ cap_sys_nice=ep) record kwin_file_capability INFO cap_sys_nice:ep ;;
        '') record kwin_file_capability INFO absent ;;
        *) record kwin_file_capability INFO other ;;
    esac
else
    record kwin_file_capability INFO unavailable
fi

# Fetch signed Debian indexes into scratch space. Print only a summary because
# APT's raw output can include internal mirror URLs or proxy details.
apt_dir=$(mktemp -d /tmp/mmga-apt-smoke.XXXXXXXX) || exit 1
trap 'rm -rf -- "$apt_dir"' EXIT
trap 'exit 1' HUP INT TERM
chmod 0755 "$apt_dir"
mkdir "$apt_dir/lists"
cat >"$apt_dir/probe.conf" <<'APT'
#clear APT::Update::Pre-Invoke;
#clear APT::Update::Post-Invoke;
#clear APT::Update::Post-Invoke-Success;
APT
set -- -c "$apt_dir/probe.conf" -o "Dir::State::lists=$apt_dir/lists" \
    -o "Dir::Cache::pkgcache=$apt_dir/pkgcache.bin" -o "Dir::Cache::srcpkgcache=$apt_dir/srcpkgcache.bin" \
    -o APT::Update::Error-Mode=any -o Acquire::Retries=0 \
    -o Acquire::http::Timeout=15 -o Acquire::https::Timeout=15
if timeout -k 2s 110s apt-get "$@" update >"$apt_dir/update.log" 2>&1; then
    record apt_update PASS
else
    record apt_update FAIL
    failed=1
fi
awk '
    /^Get:/ { fetched++ }
    /^Hit:/ { hits++ }
    /^Err:/ { errors++ }
    /^E:/ { errors++ }
    /^W:/ { warnings++ }
    END { printf "MMGA\tapt_output\tINFO\tfetched:%d hits:%d errors:%d warnings:%d\n", fetched, hits, errors, warnings }
' "$apt_dir/update.log"
if apt-get "$@" indextargets --format '$(CODENAME)' 'Created-By: Packages' 2>/dev/null | grep -qx trixie; then
    record apt_trixie_index PASS
else
    record apt_trixie_index FAIL
    failed=1
fi
exit "$failed"
GUEST_ROOT

desktop_identity_expected=$(awk -F '\t' '
    $1 == "desktop_identity_expected" && $2 == "PASS" && $3 ~ /^[0-9]+:[0-9]+$/ {print $3}
' "$report")
guest_probe_started=1
guest 55s mmga <<'GUEST_DESKTOP'
set -u
failed=0
record() { printf 'MMGA\t%s\t%s\t%s\n' "$1" "$2" "${3:-}"; }
check() {
    name=$1
    shift
    if "$@" >/dev/null 2>&1; then
        record "$name" PASS
    else
        record "$name" FAIL
        failed=1
    fi
}

desktop_identity="$(id -u):$(id -g)"
record desktop_identity_actual INFO "$desktop_identity"
check desktop_identity test "$desktop_identity" = "$8"
check desktop_gpu_group grep -qw 786 <<EOF
$(id -G)
EOF
if id -G | grep -qw 3003; then
    record desktop_android_inet_group INFO present
else
    record desktop_android_inet_group INFO absent
fi
check desktop_home test -w /home/mmga
for app in kwin_wayland plasmashell dolphin konsole; do
    check "desktop_$app" command -v "$app"
done

for node in /dev/mali0 /dev/dri/card0 /dev/dma_heap/system; do
    key=$(printf '%s' "${node#/dev/}" | tr / _)
    if [ -c "$node" ]; then
        record "device_$key" INFO "$(stat -c '%a %u:%g %t:%T' "$node")"
    fi
    if [ "$9" = panel ] && [ "$node" = /dev/dri/card0 ]; then
        check mediatek_drm_node test -c "$node"
    else
        available() { [ -c "$node" ] && [ -r "$node" ] && [ -w "$node" ]; }
        check "desktop_access_$key" available
    fi
done

check dns timeout 12s getent ahostsv4 "$1"
if ! python3 - "$2" "$3" <<'PYTHON'
import errno
import socket
import sys
import urllib.error
import urllib.request

failed = False
try:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM):
        print("MMGA\tinet_socket\tPASS\t")
except OSError as error:
    print(f"MMGA\tinet_socket\tFAIL\t{errno.errorcode.get(error.errno, type(error).__name__)}")
    failed = True

for name, url in zip(("https", "local_http"), sys.argv[1:]):
    if not url:
        print(f"MMGA\t{name}\tSKIP\tno endpoint supplied")
        continue
    try:
        with urllib.request.urlopen(url, timeout=8) as response:
            if name == "https" and not response.geturl().startswith("https://"):
                raise ValueError("expected HTTPS")
            if not 200 <= response.status < 300:
                raise ValueError("expected HTTP 2xx")
            response.read(1)
            print(f"MMGA\t{name}\tPASS\tstatus:{response.status}")
    except urllib.error.HTTPError as error:
        print(f"MMGA\t{name}\tFAIL\tHTTPError:{error.code}")
        failed = True
    except urllib.error.URLError as error:
        reason = error.reason
        detail = type(reason).__name__
        if isinstance(reason, OSError) and reason.errno is not None:
            detail += f":{errno.errorcode.get(reason.errno, reason.errno)}"
        print(f"MMGA\t{name}\tFAIL\t{detail}")
        failed = True
    except (OSError, ValueError) as error:
        print(f"MMGA\t{name}\tFAIL\t{type(error).__name__}")
        failed = True
sys.exit(failed)
PYTHON
then
    failed=1
fi

check android_storage_mount mountpoint -q "$7"
check android_storage_read test "$(cat "$5" 2>/dev/null)" = "$4"
write_marker() (
    umask 022
    set -C
    printf '%s\n' "$1" >"$2" && [ "$(cat "$2")" = "$1" ]
)
check android_storage_write write_marker "$4" "$6"
exit "$failed"
GUEST_DESKTOP

if device 10s "test \"\$(cat '$android_read_marker' 2>/dev/null)\" = '$nonce'" >/dev/null 2>&1; then
    record android_storage_host_visibility PASS
else
    record android_storage_host_visibility FAIL
    result=1
fi

if device 10s true >/dev/null 2>&1; then
    record boot_continuity PASS
else
    record boot_continuity FAIL
    result=1
fi
exit "$result"
