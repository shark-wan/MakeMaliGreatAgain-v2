#!/system/bin/sh

init_mount() {
    nsenter -t 1 -m -- "$@"
}

mount_source_matches() {
    awk -v source="${source_lib#/data}" -v target="$1" '
        $4 == source && $5 == target && $6 ~ /(^|,)ro(,|$)/ { found = 1 }
        END { exit !found }
    ' /proc/1/mountinfo
}

is_anland_library_path() {
    case "$1" in
        /data/app/~~*/com.anland.consumer-*/lib/arm64/libanland_consumer.so)
            case "$1" in *[!a-zA-Z0-9/_.~=-]*|*/../*|*/./*) return 1;; esac
            return 0;;
    esac
    return 1
}

drop_overlay() {
    local target
    target=$(cat "$runtime/target" 2>/dev/null) || return 0
    if is_anland_library_path "$target" && mount_source_matches "$target"; then
        init_mount umount -l "$target" || return 1
        log "Detached the Anland overlay"
    fi
    rm -f "$runtime/target"
}

prepare_source() {
    mount_source_matches "$source_lib" && return 0
    cp "$payload_lib" "$source_lib" &&
        chmod 0555 "$source_lib" &&
        chcon u:object_r:apk_data_file:s0 "$source_lib" &&
        init_mount "$busybox" mount -o bind "$source_lib" "$source_lib" ||
        return 1
    if ! init_mount "$busybox" mount -o remount,bind,ro,nodev,nosuid "$source_lib" "$source_lib"; then
        init_mount umount -l "$source_lib"
        return 1
    fi
    mount_source_matches "$source_lib"
}

package_uid() {
    awk -v package="$1" '$1 == package && $2 ~ /^[0-9]+$/ { print $2 }' \
        /data/system/packages.list 2>/dev/null
}

package_apk() {
    local path
    path=$(timeout 4 /system/bin/cmd package path --user 0 "$anland" </dev/null 2>/dev/null) || return 1
    case "$path" in
        package:/data/app/*/base.apk) printf '%s\n' "${path#package:}"; return;;
    esac
    return 1
}

anland_has_root() {
    [ "$(timeout 3 "$busybox" setuidgid "$1" /system/bin/su -c '/system/bin/id -u' 2>/dev/null)" = 0 ]
}

enable_anland_root_for_boot() {
    local uid mgr profile
    uid=$1
    anland_has_root "$uid" && return 0
    mgr=$(package_uid "$manager")
    case "$mgr" in ''|*[!0-9]*) return 1;; esac
    "$ksud" temporary-root apply --help >/dev/null 2>&1 || return 1
    profile=$(printf '{"name":"com.anland.consumer","currentUid":%s,"allowSu":true,"rootUseDefault":true,"uid":0,"gid":0,"groups":[],"capabilities":[],"context":"u:r:ksu:s0","namespace":0,"nonRootUseDefault":true,"umountModules":true,"flags":0}' "$uid")
    "$ksud" temporary-root apply "$mgr" 0 false "$profile" || return 1
    [ "$("$ksud" temporary-root status "$uid")" = boot ] && anland_has_root "$uid"
}

reconcile_anland() {
    local apk target previous uid
    uid=$(package_uid "$anland")
    apk=
    [ -z "$uid" ] || apk=$(package_apk)
    target=${apk%/*}/lib/arm64/libanland_consumer.so
    previous=$(cat "$runtime/target" 2>/dev/null)
    if [ -n "$previous" ] && [ "$previous" != "$target" ]; then
        drop_overlay || return 1
    fi
    if ! is_anland_library_path "$target" || [ "$apk" != "${target%/lib/arm64/*}/base.apk" ]; then
        return 2
    fi
    case "$uid" in ''|*[!0-9]*) return 2;; esac
    [ "$uid" -ge 10000 ] && [ "$uid" -lt 20000 ] || return 3
    hash_is "$apk" "$apk_sha" || return 3

    if ! mount_source_matches "$target"; then
        hash_is "$target" "$stock_lib_sha" || return 3
        prepare_source || return 1
        printf '%s\n' "$target" > "$runtime/target" || return 1
        init_mount "$busybox" mount -o bind "$source_lib" "$target" || return 1
        if ! mount_source_matches "$target"; then
            init_mount umount -l "$target"
            return 1
        fi
        log "Mounted the Anland 5.24 DMA-BUF library for Android user 0"
    fi
    enable_anland_root_for_boot "$uid" || return 4
}

start_anland_runtime() {
    runtime=$module/run
    source_lib=$runtime/libanland_consumer.so
    payload_lib=$module/payload/libanland_consumer.so
    mkdir -m 0700 -p "$runtime" || exit 1
    exec 9>"$runtime/service.lock" || exit 1
    flock -n 9 9>&9 || exit 0
    exec >"$runtime/service.log" 2>&1
}

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*"
}

run_anland_service() {
    refresh_supported=0
    if hash_is /system/framework/oplus-services.jar 354e2ab8c1b0721ace6c71c7166fbd9d2088ffc066bd077b4455949b53892bf5; then
        . "$module/refresh-policy.sh"
        refresh_supported=1
        trap 'restore_refresh_at_exit' EXIT
        trap 'exit 0' HUP INT TERM
        restore_refresh || log 'Pending same-boot Anland display settings restoration.'
    fi

    last_result=
    while enabled; do
        reconcile_anland
        result=$?
        if [ "$result" != "$last_result" ]; then
            case "$result" in
                0) log "Anland ready";;
                2) log "Waiting for the original Anland 5.24 APK";;
                3) log "Installed Anland APK or native library did not match";;
                4) log "Anland root is unavailable. On standard KernelSU grant it in Manager.";;
                *) log "Could not create the Anland overlay";;
            esac
            last_result=$result
        fi
        # A bounded retry also covers an APK installed after Android has booted.
        case "$result" in
            0|3|4) wait_seconds=30;;
            *) wait_seconds=2;;
        esac
        if [ "$refresh_supported" = 1 ] && [ "$result" = 0 ]; then
            while enabled && [ "$wait_seconds" -gt 0 ]; do
                reconcile_refresh
                sleep 2
                wait_seconds=$((wait_seconds - 2))
            done
        else
            if [ "$refresh_supported" = 1 ]; then
                restore_refresh || log 'Anland display settings restoration is pending.'
            fi
            sleep "$wait_seconds"
        fi
    done
    if [ "$refresh_supported" = 1 ]; then
        restore_refresh || log 'Retrying Anland display settings restoration after overlay cleanup.'
    fi
    drop_overlay
    if mount_source_matches "$source_lib"; then
        init_mount umount -l "$source_lib"
    fi
}
