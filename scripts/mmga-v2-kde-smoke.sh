#!/usr/bin/env bash
# Check desktop defaults in an already running Ubuntu ARM64 KDE candidate.
set -euo pipefail

usage() {
    printf 'Usage: %s [--serial ADB_SERIAL] CONTAINER\n' "${0##*/}"
}

serial=127.0.0.1:5555
if [[ ${1:-} == --serial && $# -ge 2 ]]; then
    serial=$2
    shift 2
fi
if [[ ${1:-} == --help ]]; then usage; exit; fi
if (( $# != 1 )) || [[ ! $1 =~ ^[[:alnum:]][[:alnum:]_-]*$ ]]; then
    usage >&2
    exit 2
fi
container=$1
scripts=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
if [[ $serial == *:* ]]; then timeout 8s adb connect "$serial" >&2; fi
adb=(adb -s "$serial" shell -T)
remote_uid=$(timeout 8s "${adb[@]}" 'id -u')
device() {
    local limit=$1 command=$2
    if [[ ${remote_uid%$'\r'} != 0 ]]; then command="su -c '$command'"; fi
    timeout -k 2s "$limit" "${adb[@]}" "$command"
}

cli=$(device 8s '/system/bin/sh -s' <<'ANDROID'
for cli in /data/local/Droidspaces/bin/droidspaces /data/local/droidspaces/bin/droidspaces; do
    if [ -x "$cli" ]; then printf '%s\n' "$cli"; exit; fi
done
exit 1
ANDROID
)
case $cli in
    /data/local/Droidspaces/bin/droidspaces|/data/local/droidspaces/bin/droidspaces) ;;
    *) printf 'Droidspaces CLI unavailable.\n' >&2; exit 1 ;;
esac

{
    cat <<'GUEST'
set -euo pipefail
fail() { printf 'FAIL %s\n' "$*" >&2; exit 1; }
. /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 26.04 && $(dpkg --print-architecture) == arm64 ]] || fail 'Expected Ubuntu 26.04 ARM64'
systemctl is-active --quiet mmga-droidspaces-desktop.service || fail 'MMGA desktop service is not running'
desktop=$(systemctl show --property=MainPID --value mmga-droidspaces-desktop.service)
[[ $desktop =~ ^[1-9][0-9]*$ && $desktop != 1 ]] || fail 'MMGA desktop service has no main process'
uid=$(id -u MMGA)
plasma=$(pgrep -u "$uid" -x plasmashell) || fail 'Plasma Shell process unavailable'
[[ $plasma =~ ^[1-9][0-9]*$ ]] || fail 'More than one Plasma Shell process for MMGA'
[[ $(readlink "/proc/$plasma/ns/mnt") == "$(readlink "/proc/$desktop/ns/mnt")" ]] || fail 'Plasma Shell is outside the desktop service mount namespace'

session=(PATH=/usr/sbin:/usr/bin:/bin)
while IFS= read -r -d '' entry; do
    case ${entry%%=*} in
        HOME|USER|LOGNAME|SHELL|LANG|LANGUAGE|LC_*|DBUS_SESSION_BUS_ADDRESS|XDG_RUNTIME_DIR|\
        XDG_SESSION_TYPE|XDG_CURRENT_DESKTOP|XDG_CONFIG_HOME|XDG_CONFIG_DIRS|QT_QPA_PLATFORM|WAYLAND_DISPLAY|\
        QT_IM_MODULES|XMODIFIERS|MESA_LOADER_DRIVER_OVERRIDE|GALLIUM_DRIVER|\
        VK_DRIVER_FILES|VK_ICD_FILENAMES|VK_LOADER_LAYERS_DISABLE|PANVK_KBASE_DRI3|LD_LIBRARY_PATH)
            session+=("$entry") ;;
    esac
done <"/proc/$plasma/environ"

exec timeout -k 4s 38s nsenter --target "$plasma" --mount -- \
    /usr/bin/setpriv --reuid=MMGA --regid=MMGA --init-groups -- \
    /usr/bin/env -i "${session[@]}" /bin/bash -s <<'SESSION'
set -euo pipefail
fail() { printf 'FAIL %s\n' "$*" >&2; exit 1; }
cd -- "${HOME:?}"

[[ ${XDG_SESSION_TYPE:-} == wayland && -n ${DBUS_SESSION_BUS_ADDRESS:-} ]] || fail 'Plasma session environment unavailable'
[[ -S ${XDG_RUNTIME_DIR:?}/${WAYLAND_DISPLAY:?} ]] || fail 'Plasma Wayland socket unavailable'
[[ ${LANG:-} == zh_CN.UTF-8 && $(locale charmap) == UTF-8 ]] || fail 'Plasma does not have a usable Chinese UTF-8 locale'
[[ $(kreadconfig6 --file plasma-localerc --group Translations --key LANGUAGE) == zh_CN:en_US ]] || fail 'Plasma translation preference differs'
font=$(fc-match --format='%{family}' :lang=zh-cn)
[[ $font == *Noto*CJK* ]] || fail "Chinese font mismatch ($font)"
printf 'PASS Plasma LANG=%s charmap=UTF-8 Chinese font=%s\n' "$LANG" "$font"

[[ $(kreadconfig6 --file kwalletrc --group Wallet --key Enabled --default true) == false ]] || fail 'KWallet is enabled'

[[ ${SHELL:-} == /bin/bash ]] || fail 'Plasma does not export SHELL=/bin/bash'
(
    work=$(mktemp -d)
    konsole_pid=
    cleanup() {
        if [[ -n $konsole_pid ]]; then
            kill "$konsole_pid" 2>/dev/null || true
            wait "$konsole_pid" 2>/dev/null || true
        fi
        rm -rf -- "$work"
    }
    trap cleanup EXIT
    trap 'exit 1' HUP INT TERM
    export HISTFILE=/dev/null PROMPT_COMMAND="printf '%s\n' MMGA_DEFAULT_SHELL_OK"
    /usr/bin/konsole --separate --workdir "$work" >"$work/konsole.log" 2>&1 &
    konsole_pid=$!

    shell_pid=
    for ((attempt=0; attempt<40; attempt++)); do
        if shell_pid=$(pgrep -P "$konsole_pid" -x bash); then break; fi
        kill -0 "$konsole_pid" 2>/dev/null || break
        sleep 0.25
    done
    if [[ ! $shell_pid =~ ^[1-9][0-9]*$ || $(readlink "/proc/$shell_pid/fd/0") != /dev/pts/* ]]; then
        cat "$work/konsole.log" >&2
        fail 'Konsole did not start its default Bash shell on a PTY'
    fi

    bus= object=
    while IFS= read -r -d '' entry; do
        case $entry in
            KONSOLE_DBUS_SERVICE=*) bus=${entry#*=} ;;
            KONSOLE_DBUS_SESSION=*) object=${entry#*=} ;;
        esac
    done <"/proc/$shell_pid/environ"
    [[ $bus =~ ^:[0-9]+\.[0-9]+$ && $object =~ ^/Sessions/[0-9]+$ ]] || fail 'Konsole D-Bus session unavailable'
    screen=
    for ((attempt=0; attempt<12; attempt++)); do
        screen=$(busctl --user --timeout=1s call "$bus" "$object" org.kde.konsole.Session \
            getAllDisplayedText b true 2>"$work/bus.log") || true
        [[ $screen == *MMGA_DEFAULT_SHELL_OK* ]] && break
        sleep 0.25
    done
    if [[ $screen != *MMGA_DEFAULT_SHELL_OK* ]]; then
        cat "$work/konsole.log" "$work/bus.log" >&2
        fail 'Bash prompt marker did not appear in Konsole'
    fi
    if grep -Eq 'Program to run not set|No command line arguments specified|Detected locale|Could not find.*shell' "$work/konsole.log" ||
        [[ $screen == *'Please check your profile settings'* || $screen == *'请检查配置方案的设置'* ]]; then
        cat "$work/konsole.log" >&2
        printf '%s\n' "$screen" >&2
        fail 'Konsole reported a shell or locale warning'
    fi
    printf '%s\n' 'PASS Konsole default profile opened Bash on a PTY, displayed its prompt, and had no shell or locale warning'
)

grep -qx 'DefaultIM=pinyin' "${XDG_CONFIG_HOME:-$HOME/.config}/fcitx5/profile" || fail 'Fcitx5 default profile does not select Pinyin'
busctl --user --timeout=3s status org.fcitx.Fcitx5 >/dev/null || fail 'Fcitx5 is absent from the Plasma session bus'
/usr/bin/python3 - <<'PYTHON'
GUEST
    cat -- "$scripts/mmga-v2-fcitx-pinyin.py"
    cat <<'GUEST'
PYTHON

if pgrep -u "$UID" -x 'kwalletd6|ksecretd' >/dev/null; then fail 'A KWallet daemon is running'; fi
printf '%s\n' 'PASS KWallet disabled for the automatic login account and wallet daemons absent'
SESSION
GUEST
} | device 48s "$cli --name=$container --user=root --stdin run -- /bin/bash -s"
