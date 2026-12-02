#!/system/bin/sh

if [ -n "${ASH_STANDALONE:-}" ]; then
    unset ASH_STANDALONE
    exec /system/bin/sh "$0" "$@"
fi

PATH=/system/bin:/system/xbin:/vendor/bin
export PATH
umask 077
module=${0%/*}
module_root=${MMGA_KSU_ROOT:-$module}
. "$module/anland-identity.sh"
. "$module/anland-lifecycle.sh"
legacy=/data/adb/modules/mmga_opd2407_panel

legacy_enabled() {
    [ "$module_root" = "$module" ] || return 1
    grep -qxF 'id=mmga_opd2407_panel' "$legacy/module.prop" 2>/dev/null &&
        [ ! -e "$legacy/disable" ] && [ ! -e "$legacy/remove" ]
}

enabled() {
    [ -f "$module_root/module.prop" ] && [ ! -e "$module_root/disable" ] &&
        [ ! -e "$module_root/remove" ] && ! legacy_enabled
}

check_host() {
    [ "$(id -u)" = 0 ] && [ -x "$busybox" ] || return 1
    (cd "$module/payload" && sha256sum -c SHA256SUMS) || return 1
    apk=$(package_apk) || { log 'Anland 5.24 is required for Android user 0.'; return 1; }
    is_anland_library_path "${apk%/*}/lib/arm64/libanland_consumer.so" &&
        hash_is "$apk" "$apk_sha" || { log 'Installed Anland APK does not match.'; return 1; }
    log 'Anland 5.24 APK and replacement JNI match.'
}

case "$#" in
    0) ;;
    1) [ "$1" = --check-host ] || exit 2; check_host; exit "$?";;
    *) exit 2;;
esac

if legacy_enabled; then
    log 'The enabled MMGA OPD2407 combined module already manages Anland.'
    exit 0
fi
enabled || exit 0
start_anland_runtime
boot_id=$(cat /proc/sys/kernel/random/boot_id) || exit 1
(cd "$module/payload" && sha256sum -c SHA256SUMS) || exit 1
run_anland_service
log 'Anland overlay stopped.'
