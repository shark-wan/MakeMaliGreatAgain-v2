#!/bin/sh
# KWin starts Fcitx 5 for the Wayland input-method protocol. The Plasma
# session learns the Xwayland display after KWin creates that connection.
[ -n "${DISPLAY:-}" ] || exit 0
attempt=0
until /usr/bin/fcitx5-remote --check >/dev/null 2>&1; do
    [ "$attempt" -lt 20 ] || exit 0
    attempt=$((attempt + 1))
    sleep 0.25
done
/usr/bin/fcitx5-remote --check -x 2>/dev/null || :
