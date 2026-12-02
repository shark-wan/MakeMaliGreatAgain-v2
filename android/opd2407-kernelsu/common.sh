#!/system/bin/sh

driver=mali_kbase_mt6897_r44
driver_sys=/sys/module/$driver
mali_module=/sys/module/mmga_mali_pidns
kernel=6.1.134-android14-11-o-gd252f36df142-dsext

host_abi_matches() {
    test "$(getprop ro.product.model)" = OPD2407 &&
        test "$(uname -r)" = "$kernel" &&
        hash_is /sys/kernel/btf/vmlinux 3a53a0d82c5e032f41195066ff355303d32a8209ddeb9e0a50475e2bb833080e &&
        hash_is "/vendor/lib/modules/$driver.ko" de21419f26644dd96a182881d4c1bcc1a98cc568b19c654526deea6a35fa347f
}

driver_abi_matches() {
    test "$(cat "$driver_sys/srcversion")" = 3E59E72FC8E9374F3A341D3 &&
        hash_is "$driver_sys/notes/.note.gnu.build-id" a232cebb8af61c8260106908fdc1776d896ea43a084232468c48e07de397d832
}

is_module_file() {
    [ -f "$1" ] && [ ! -L "$1" ]
}

is_module_directory() {
    [ -d "$1" ] && [ ! -L "$1" ] &&
        is_module_file "$1/module.prop" &&
        grep -qxF "id=$2" "$1/module.prop" 2>/dev/null
}

is_container_name() {
    case "$1" in
        ''|-*|*[!a-zA-Z0-9_-]*) return 1;;
    esac
}
