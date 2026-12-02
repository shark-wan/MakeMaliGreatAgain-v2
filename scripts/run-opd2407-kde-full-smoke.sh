#!/usr/bin/env bash
# Exercise the profile in the live Plasma session of an imported rootfs.
set -euo pipefail

if [[ $# != 4 || ! $2 =~ ^[a-f0-9-]{36}$ || ! $3 =~ ^[A-Za-z0-9_-]+$ ]]; then
    printf 'Usage: %s SERIAL BOOT_ID CONTAINER NEW_OUTPUT_DIR\n' "${0##*/}" >&2
    exit 2
fi
serial=$1
boot=$2
container=$3
out=$4
mkdir -- "$out"
cli=/data/local/Droidspaces/bin/droidspaces

timeout -k 3s 90s adb -s "$serial" shell -T \
    "test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot' &&
     test \"\$(getenforce)\" = Enforcing &&
     exec '$cli' --name='$container' --user=mmga --stdin run -- /bin/bash -s" \
    >"$out/desktop.log" 2>&1 <<'GUEST'
set -euo pipefail
work=$(mktemp -d)
scale_changed=0
cleanup() {
    if (( scale_changed )); then
        kscreen-doctor "output.$output_id.scale.$original_scale" || true
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT

uid=$(id -u)
[[ $uid == 9000 ]]
compositor=$(pgrep -u "$uid" -xo kwin_wayland)
env_file=$work/compositor.env
tr '\0' '\n' <"/proc/$compositor/environ" >"$env_file"
session_var() {
    local key=$1 value
    value=$(sed -n "s/^$key=//p" "$env_file")
    [[ -n $value ]]
    export "$key=$value"
}
session_var XDG_RUNTIME_DIR
session_var DBUS_SESSION_BUS_ADDRESS
session_var LANG
export XDG_SESSION_TYPE=wayland WAYLAND_DISPLAY=wayland-0
[[ -S $XDG_RUNTIME_DIR/$WAYLAND_DISPLAY ]]
[[ $LANG == zh_CN.UTF-8 ]]
fc-match -f '%{family}\n' :lang=zh-cn | tee "$work/font"
grep -q 'Noto.*CJK' "$work/font"

kscreen-doctor -o
kscreen-doctor -j >"$work/original.json"
read -r output_id original_scale test_scale < <(python3 - "$work/original.json" <<'PY'
import json
import sys
with open(sys.argv[1], encoding="utf-8") as source:
    output, = (item for item in json.load(source)["outputs"] if item["enabled"])
scale = float(output["scale"])
print(output["id"], scale, 1.0 if scale == 1.25 else 1.25)
PY
)
kscreen-doctor "output.$output_id.scale.$test_scale"
scale_changed=1
kscreen-doctor -j >"$work/scaled.json"
python3 - "$work/scaled.json" "$output_id" "$test_scale" <<'PY'
import json
import sys
with open(sys.argv[1], encoding="utf-8") as source:
    output, = (item for item in json.load(source)["outputs"] if str(item["id"]) == sys.argv[2])
assert abs(output["scale"] - float(sys.argv[3])) < 0.001, output
print(f"KScreen output {output['id']} scale {output['scale']}")
PY
kscreen-doctor "output.$output_id.scale.$original_scale"
scale_changed=0

timeout 6s busctl --user call org.fcitx.Fcitx5 /controller \
    org.fcitx.Fcitx.Controller1 AvailableInputMethods >"$work/fcitx"
grep -Fq '"pinyin"' "$work/fcitx"
grep -iq '^Name=pinyin$' "$HOME/.config/fcitx5/profile"
wpctl status
pactl list short sinks
pactl list short sources
timeout 12s busctl --user introspect org.freedesktop.portal.Desktop \
    /org/freedesktop/portal/desktop >"$work/portal"
grep -E '^org[.]freedesktop[.]portal[.]FileChooser +interface' "$work/portal"
grep -E '^org[.]freedesktop[.]portal[.]ScreenCast +interface' "$work/portal"
timeout 6s busctl --user call org.freedesktop.portal.Desktop /org/freedesktop/portal/desktop \
    org.freedesktop.portal.Settings Read ss org.freedesktop.appearance color-scheme
printf '%s\n' 'KDE full profile runtime checks passed.'
GUEST
cat -- "$out/desktop.log"
