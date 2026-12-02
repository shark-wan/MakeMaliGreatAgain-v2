#!/system/bin/sh

refresh_opt_out=$module/no-anland-144hz
touch_idle_lease=$runtime/touch-idle-lease
peak_lease=$runtime/peak-refresh-rate-lease
stock_peak=120.00001
anland_peak=144.00002
refresh_focus=
refresh_target=
refresh_held=0

display_settings() {
    # Android's settings command forwards its descriptors through Binder.
    # system_server cannot receive the KernelSU module's private log file.
    timeout 1 settings "$@" </dev/null 2>/dev/null
}

display_dump() {
    timeout 2 dumpsys -t 1 "$@" </dev/null 2>/dev/null
}

touch_idle_state() {
    local dump
    dump=$(display_dump oplus_vrr_service) || return 1
    printf '%s\n' "$dump" | awk '
        $1 == "TouchIdle" && $2 == "switch:" && $3 ~ /^(true|false)$/ { count++; value=$3 }
        END { if (count != 1) exit 1; print value }
    '
}

restore_touch_idle() {
    local owner state
    [ -e "$touch_idle_lease" ] || return 0
    owner=$(cat "$touch_idle_lease") || return 1
    # The ColorOS service switch is runtime state. Never restore an earlier boot.
    if [ "$owner" != "$boot_id" ]; then
        rm -f "$touch_idle_lease"
        return
    fi
    state=$(touch_idle_state) || return 1
    if [ "$state" = false ]; then
        display_dump oplus_vrr_service oti true >/dev/null || return 1
        [ "$(touch_idle_state)" = true ] || return 1
    fi
    rm -f "$touch_idle_lease" || return 1
    log 'Restored ColorOS TouchIdle.'
}

current_peak() {
    local peak
    peak=$(display_settings --user 0 get system peak_refresh_rate) || return 1
    printf '%s\n' "$peak" | awk '
        NR == 1 && /^(null|[0-9]+([.][0-9]+)?)$/ { value=$0 }
        END { if (NR != 1 || value == "") exit 1; print value }
    '
}

restore_peak() {
    local owner peak
    [ -e "$peak_lease" ] || return 0
    owner=$(cat "$peak_lease") || return 1
    # ColorOS initializes its own peak on every boot.
    if [ "$owner" != "$boot_id" ]; then
        rm -f "$peak_lease"
        return
    fi
    peak=$(current_peak) || return 1
    if [ "$peak" = "$anland_peak" ]; then
        display_settings --user 0 put system peak_refresh_rate "$stock_peak" >/dev/null || return 1
        peak=$(current_peak) || return 1
        [ "$peak" != "$anland_peak" ] || return 1
    fi
    rm -f "$peak_lease" || return 1
    if [ "$peak" = "$stock_peak" ]; then
        log "ColorOS peak refresh rate returned to $stock_peak Hz."
    else
        log "Released the peak refresh rate after ColorOS changed it to $peak."
    fi
}

restore_refresh() {
    local status=0
    refresh_held=0
    refresh_focus=
    restore_touch_idle || status=1
    restore_peak || status=1
    return "$status"
}

restore_refresh_at_exit() {
    local attempt
    for attempt in 1 2 3; do
        restore_refresh && return 0
        sleep 1
    done
    log 'The Anland display settings could not be restored. Same-boot recovery is pending.'
}

eligible_focus() {
    local dump
    enabled && [ ! -e "$refresh_opt_out" ] || return 1
    dump=$(display_dump window displays) || return 1
    printf '%s\n' "$dump" | awk '
        /^  Display: mDisplayId=/ { displays++; primary=($2 == "mDisplayId=0"); next }
        /^  mTopFocusedDisplayId=/ { top_seen=1; top_primary=($1 == "mTopFocusedDisplayId=0") }
        !primary { next }
        /^  mCurrentFocus=Window\{[0-9a-f]+ u0 com[.]anland[.]consumer\/(com[.]anland[.]consumer[.])?SecondaryActivity\}$/ {
            sub(/^  mCurrentFocus=/, "")
            focus=$0
        }
        /^  mFocusedApp=ActivityRecord\{[0-9a-f]+ u0 com[.]anland[.]consumer\/([.]|com[.]anland[.]consumer[.])SecondaryActivity / { activity=1 }
        $1 == "mAwake=true" && $3 == "mScreenOnFully=true" { awake=1 }
        $1 == "mShowingDream=false" { no_dream=1 }
        $1 == "isKeyguardShowing=false" { unlocked=1 }
        END {
            if ((top_seen ? !top_primary : displays != 1) || !focus || !activity || !awake || !no_dream || !unlocked)
                exit 1
            print focus
        }
    '
}

anland_has_144_vote() {
    local dump power
    power=$(display_settings get global low_power) || return 1
    case "$power" in 0|null) ;; *) return 1;; esac
    dump=$(display_dump oplusscreenmode) || return 1
    printf '%s\n' "$dump" | awk -v focus="$1" '
        /^com[.]anland[.]consumer: [0-9]+-[0-9]+-[0-9]+-4;-$/ { override=1 }
        $0 == "mCurrentPickMode=3" { high=1 }
        $0 == "mCurrentDefaultRateId =3" { default_high=1 }
        /^pickWin:/ {
            picks++
            picked=($0 == "pickWin:" focus)
        }
        picked && /^PRIORITY_WINDOW_REQUEST -> Vote\{/ {
            if ($0 == "PRIORITY_WINDOW_REQUEST -> Vote{mRefreshRate=144.0, mMinRefreshRate=144.0, mRequestSource=null}")
                vote=1
            else
                conflict=1
        }
        END { exit !(override && high && default_high && picks == 1 && vote && !conflict) }
    '
}

running_verified_overlay() {
    local apk target pid inode
    apk=$(package_apk) && hash_is "$apk" "$apk_sha" || return 1
    target=${apk%/*}/lib/arm64/libanland_consumer.so
    is_anland_library_path "$target" && mount_source_matches "$target" || return 1
    pid=$(pidof "$anland") || return 1
    case "$pid" in ''|0*|1|*[!0-9]*) return 1;; esac
    [ "$source_lib" -ef "/proc/$pid/root$target" ] || return 1
    inode=$(stat -c '%i' "$source_lib") || return 1
    awk -v path="$target" -v inode="$inode" '$5 == inode && $6 == path { found=1 } END { exit !found }' \
        "/proc/$pid/maps" || return 1
    refresh_target=$target
}

record_refresh_lease() {
    printf '%s\n' "$boot_id" >"$1.tmp" && mv -f "$1.tmp" "$1"
}

raise_anland_peak() {
    record_refresh_lease "$peak_lease" || return 1
    if ! display_settings --user 0 put system peak_refresh_rate "$anland_peak" >/dev/null ||
        [ "$(current_peak)" != "$anland_peak" ]; then
        log 'Could not verify the Anland peak refresh rate change.'
        return 1
    fi
    log 'Temporarily raised the ColorOS peak for the foreground Anland 144 Hz vote.'
}

reconcile_refresh() {
    local focus peak original
    if ! focus=$(eligible_focus) || { [ "$refresh_held" = 1 ] && ! mount_source_matches "$refresh_target"; }; then
        restore_refresh
        return
    fi
    if ! peak=$(current_peak); then
        restore_refresh
        return
    fi
    case "$peak" in
        "$stock_peak"|"$anland_peak"|144|144.0) ;;
        *) restore_refresh; return;;
    esac
    if ! anland_has_144_vote "$focus"; then
        restore_refresh
        return
    fi
    if [ "$refresh_held" = 1 ] && [ "$refresh_focus" = "$focus" ]; then
        # ColorOS can briefly return to its 120 Hz high-refresh peak during
        # surface recreation, while the same focused window still votes 144 Hz.
        # Keep the TouchIdle lease through that transition.
        [ "$peak" = "$stock_peak" ] || return 0
        [ "$(eligible_focus)" = "$focus" ] || { restore_refresh; return; }
        [ "$(current_peak)" = "$stock_peak" ] || return 0
        raise_anland_peak || restore_refresh
        return
    fi
    restore_refresh || return 1
    running_verified_overlay || return 0
    original=$(touch_idle_state) || return 1
    [ "$(eligible_focus)" = "$focus" ] || return 0
    [ "$(current_peak)" = "$peak" ] || return 0
    if [ "$peak" = "$stock_peak" ] && ! raise_anland_peak; then
        restore_refresh
        return 1
    fi
    if [ "$original" = true ]; then
        record_refresh_lease "$touch_idle_lease" || { restore_refresh; return 1; }
        if ! display_dump oplus_vrr_service oti false >/dev/null ||
            [ "$(touch_idle_state)" != false ]; then
            log 'Could not verify the Anland TouchIdle change.'
            restore_refresh
            return
        fi
        log 'Paused ColorOS TouchIdle while Anland is focused at a 144 Hz system peak.'
    fi
    refresh_focus=$focus
    refresh_held=1
}
