# KDE sources this file before starting KWin.
if [ -r /etc/locale.conf ]; then
    set -a
    . /etc/locale.conf
    set +a
fi

# Let native clients use KWin's text-input protocols and retain Xwayland input.
export XMODIFIERS=@im=fcitx
export QT_IM_MODULES='wayland;fcitx'

# The Droidspaces panel starts a private desktop session and D-Bus daemon.
# Keep audio in that session's runtime directory and system service cgroup.
if [ "${XDG_RUNTIME_DIR:-}" = /run/mmga-droidspaces-desktop/wayland ]; then
    (
        /usr/bin/pipewire &
        pipewire_pid=$!
        pipewire_checks=50
        while [ "$pipewire_checks" -gt 0 ] && kill -0 "$pipewire_pid" 2>/dev/null; do
            if [ -S "$XDG_RUNTIME_DIR/pipewire-0" ]; then
                /usr/bin/wireplumber &
                /usr/bin/pipewire-pulse &
                exit 0
            fi
            sleep 0.05
            pipewire_checks=$((pipewire_checks - 1))
        done
        printf '%s\n' 'PipeWire did not open its session socket.' >&2
    ) </dev/null >>"$XDG_RUNTIME_DIR/mmga-audio.log" 2>&1 &
fi
