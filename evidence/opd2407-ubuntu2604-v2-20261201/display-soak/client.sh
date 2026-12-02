set -euo pipefail
set -a
source /etc/mmga/graphics.env
set +a
export LC_ALL=C XDG_RUNTIME_DIR=/run/mmga-droidspaces-desktop/wayland WAYLAND_DISPLAY=wayland-0
export MESA_LOADER_DRIVER_OVERRIDE=zink GALLIUM_DRIVER=zink WAYLAND_DEBUG=client
test -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY"
test "$(id -un)" = MMGA
case $1 in
    zink)
        exec timeout -k 2s "$(($2 + 12))" glmark2-wayland --size 480x360 --frame-end swap \
            --benchmark "build:use-vbo=true:duration=$2"
        ;;
    vulkan)
        rc=0
        timeout -k 2s "$2" stdbuf -oL -eL vkcube --wsi wayland --width 480 --height 360 --suppress_popups || rc=$?
        test "$rc" = 124
        ;;
esac
