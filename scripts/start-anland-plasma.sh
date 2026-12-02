#!/bin/bash
# Start one Anland 5.24 Plasma session with the packaged Debian 13 backend.
# Derived from Anland 5.24 producers/kde/Debian13_v5/startup.sh, with the
# stock Qualcomm/kgsl defaults replaced by this project's PanVK/Zink runtime.
set -euo pipefail

# host-PID launch starts from Android shell, whose PATH does not contain the
# Debian tools used below. Set the container paths before any helper command.
export PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin

: "${ANLAND_SOCKET:=/run/mmga-anland/display.sock}"
: "${ANLAND_DRM_DEVICE:=/dev/dri/card0}"
: "${MMGA_DISABLE_KDE_AUTOLOCK:=1}"
: "${MESA_ROOT:=/opt/mmga/mesa-26.3.0}"
: "${WAYLAND_ROOT:=/opt/mmga/wayland-1.26.0}"

# A host-PID launch inherits Android's HOME=/, which must never become the
# Plasma session home. Resolve the session UID against the guest passwd file.
if [[ -z ${MMGA_HOME:-} ]]; then
    account=$(getent passwd "$(id -u)")
    IFS=: read -r _ _ _ _ _ MMGA_HOME _ <<<"$account"
fi
HOME="$MMGA_HOME"
XDG_RUNTIME_DIR="${MMGA_RUNTIME_DIR:-${XDG_RUNTIME_DIR:-$HOME/.local/run/mmga-anland}}"
for directory in "$HOME" "$XDG_RUNTIME_DIR"; do
    if [[ $directory != /* || $directory == / ]]; then
        printf 'invalid session directory %s\n' "$directory" >&2
        exit 2
    fi
done
export HOME XDG_RUNTIME_DIR
mkdir -p -m 0700 "$HOME" "$XDG_RUNTIME_DIR"
chmod 0700 "$XDG_RUNTIME_DIR"

# Android's lock screen remains the device security boundary. A separate KDE
# idle lock leaves Anland's consumer with a black greeter surface, so disable
# KDE autolock for the tablet desktop unless explicitly opted out.
case "$MMGA_DISABLE_KDE_AUTOLOCK" in
    1)
        kwriteconfig6 --file "$HOME/.config/kscreenlockerrc" \
            --group Daemon --key Autolock --type bool false
        kwriteconfig6 --file "$HOME/.config/kscreenlockerrc" \
            --group Daemon --key LockOnResume --type bool false
        ;;
    0)
        ;;
    *)
        echo "MMGA_DISABLE_KDE_AUTOLOCK must be 0 or 1" >&2
        exit 2
        ;;
esac

[[ -S "$ANLAND_SOCKET" ]] || { echo "missing Anland socket: $ANLAND_SOCKET" >&2; exit 1; }
[[ -c "$ANLAND_DRM_DEVICE" ]] || { echo "missing DRM node: $ANLAND_DRM_DEVICE" >&2; exit 1; }

# Droidspaces can expose card0 as a root-owned node with a host-only group, or
# bind the display directory with a mode that excludes this UID. Detect those
# access failures here instead of letting KWin retry with a black output.
if [[ ! -r "$ANLAND_SOCKET" || ! -w "$ANLAND_SOCKET" ]]; then
    echo "Anland socket is not accessible to UID $(id -u): $ANLAND_SOCKET" >&2
    exit 1
fi
if [[ ! -r "$ANLAND_DRM_DEVICE" || ! -w "$ANLAND_DRM_DEVICE" ]]; then
    echo "DRM node is not accessible to UID $(id -u): $ANLAND_DRM_DEVICE" >&2
    exit 1
fi

# The archive's graphics.env records the managed libraries. Override its
# historical absolute-.so GBM_BACKEND value with the verified backend name
# and directory used by the OPD2407 runtime.
if [[ -r /etc/mmga/graphics.env ]]; then
    set -a
    # shellcheck disable=SC1091
    source /etc/mmga/graphics.env
    set +a
fi
case "${MMGA_DESKTOP_RENDERER:-panvk}" in
    panvk)
        export MESA_LOADER_DRIVER_OVERRIDE=zink GALLIUM_DRIVER=zink
        export LIBGL_DRIVERS_PATH="$MESA_ROOT/dri" MESA_LOADER_DRIVER_DIR="$MESA_ROOT/dri"
        export VK_DRIVER_FILES=/usr/share/vulkan/icd.d/mmga-panvk.json
        export __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mmga_mesa.json
        export GBM_BACKEND=dri GBM_BACKENDS_PATH="$MESA_ROOT/gbm"
        export LD_LIBRARY_PATH="$MESA_ROOT/lib/aarch64-linux-gnu:$WAYLAND_ROOT/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
        ;;
    software)
        # Use Debian Mesa and make it win over the managed Mesa ld.so cache.
        export LIBGL_ALWAYS_SOFTWARE=1
        export MESA_LOADER_DRIVER_OVERRIDE=swrast GALLIUM_DRIVER=llvmpipe
        export LIBGL_DRIVERS_PATH=/usr/lib/aarch64-linux-gnu/dri
        export MESA_LOADER_DRIVER_DIR="$LIBGL_DRIVERS_PATH"
        export __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json
        export LD_LIBRARY_PATH="/usr/lib/aarch64-linux-gnu:$WAYLAND_ROOT/lib"
        export VK_DRIVER_FILES=/dev/null VK_ICD_FILENAMES=/dev/null
        unset GBM_BACKEND GBM_BACKENDS_PATH MMGA_EGL_WAYLAND_KOPPER PANVK_KBASE_DRI3 PANVK_KBASE_IMPORT_CLEAR PANVK_KBASE_IMPORT_SET
        ;;
    *)
        echo 'MMGA_DESKTOP_RENDERER must be panvk or software.' >&2
        exit 2
        ;;
esac

export ANLAND=1
export ANLAND_SOCKET
export ANLAND_DRM_DEVICE
export XWAYLAND_GBM_DEVICE="$ANLAND_DRM_DEVICE"
export QT_QPA_PLATFORM=wayland
export XDG_CURRENT_DESKTOP=KDE
export XDG_SESSION_DESKTOP=KDE
export XDG_SESSION_TYPE=wayland
export KDE_FULL_SESSION=true
unset DISPLAY

# startplasma-wayland starts the patched KWin. KWin reads ANLAND_SOCKET and
# selects its native Anland backend. WAYLAND_DISPLAY must also be present in
# the D-Bus activation environment for Plasma's user services.
export WAYLAND_DISPLAY=wayland-0
session_bus=()
if [[ -n ${MMGA_DESKTOP_BUS_CONFIG:-} ]]; then
    session_bus=(--config-file="$MMGA_DESKTOP_BUS_CONFIG")
fi
exec dbus-run-session "${session_bus[@]}" -- /bin/sh -c '
    export WAYLAND_DISPLAY=wayland-0
    if [ -n "${MMGA_DESKTOP_BUS_CONFIG:-}" ]; then
        # Give the document portal time to register and mount FUSE before
        # applications can activate the default copy in the restricted session.
        for attempt in 1 2 3 4 5 6 7 8 9 10; do
            findmnt -rn -M "$XDG_RUNTIME_DIR/doc" -t fuse.portal >/dev/null && break
            sleep 0.2
        done
    fi
    dbus-update-activation-environment --systemd \
        WAYLAND_DISPLAY XDG_RUNTIME_DIR QT_QPA_PLATFORM XDG_SESSION_TYPE \
        XDG_CURRENT_DESKTOP XDG_SESSION_DESKTOP KDE_FULL_SESSION \
        ANLAND_SOCKET ANLAND_DRM_DEVICE XWAYLAND_GBM_DEVICE \
        LD_LIBRARY_PATH VK_DRIVER_FILES VK_ICD_FILENAMES __EGL_VENDOR_LIBRARY_FILENAMES \
        LIBGL_ALWAYS_SOFTWARE \
        LIBGL_DRIVERS_PATH MESA_LOADER_DRIVER_OVERRIDE \
        MESA_LOADER_DRIVER_DIR GALLIUM_DRIVER GBM_BACKEND GBM_BACKENDS_PATH \
        MMGA_EGL_WAYLAND_KOPPER PANVK_KBASE_DRI3 PANVK_KBASE_IMPORT_CLEAR
    exec /usr/bin/startplasma-wayland
'
