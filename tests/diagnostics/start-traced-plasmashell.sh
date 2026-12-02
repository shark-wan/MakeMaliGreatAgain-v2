#!/bin/bash
# Start a replacement plasmashell in an existing KWin Wayland session.
# Run this inside the Debian/KDE rootfs through mmga-hostpid-exec. The caller
# supplies DBUS_SESSION_BUS_ADDRESS, LD_PRELOAD and MMGA_TRACE_FILE.
# Set WAYLAND_DEBUG=client separately when protocol-level logs are needed.
set -euo pipefail

: "${DBUS_SESSION_BUS_ADDRESS:?existing session D-Bus address is required}"
: "${XDG_RUNTIME_DIR:?existing XDG_RUNTIME_DIR is required}"
: "${LD_PRELOAD:?build and supply the EGL trace interposer}"
: "${MMGA_TRACE_FILE:?trace output path is required}"
: "${WAYLAND_DISPLAY:=wayland-0}"

export PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
export HOME=/opt/mmga-display-test/home
export QT_QPA_PLATFORM=wayland
export XDG_CURRENT_DESKTOP=KDE
export XDG_SESSION_DESKTOP=KDE
export XDG_SESSION_TYPE=wayland
export KDE_FULL_SESSION=true
export KDE_SESSION_VERSION=6
export WAYLAND_DISPLAY

if [[ -r /etc/mmga/graphics.env ]]; then
    set -a
    # shellcheck disable=SC1091
    source /etc/mmga/graphics.env
    set +a
fi
export MESA_LOADER_DRIVER_OVERRIDE=zink
export GALLIUM_DRIVER=zink
export LIBGL_DRIVERS_PATH=/opt/mmga/mesa-26.3.0/dri
export MESA_LOADER_DRIVER_DIR=/opt/mmga/mesa-26.3.0/dri
export VK_DRIVER_FILES=/usr/share/vulkan/icd.d/mmga-panvk.json
export __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mmga_mesa.json
export GBM_BACKEND=dri
export GBM_BACKENDS_PATH=/opt/mmga/mesa-26.3.0/gbm
export LD_LIBRARY_PATH=/opt/mmga/mesa-26.3.0/lib/aarch64-linux-gnu:/opt/mmga/wayland-1.26.0/lib
export ANLAND=1
export ANLAND_SOCKET=/run/mmga-anland/display.sock
export ANLAND_DRM_DEVICE=/dev/dri/card0
export XWAYLAND_GBM_DEVICE=/dev/dri/card0
export QT_WAYLAND_RECONNECT=1
export QT_AUTO_SCREEN_SCALE_FACTOR=0

exec /usr/bin/plasmashell --replace
