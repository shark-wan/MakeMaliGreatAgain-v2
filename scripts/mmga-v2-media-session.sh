#!/usr/bin/env bash
# Common staging and MediaCodec evidence for the browser and media runners.
source "$repo/scripts/mmga-v2-device.sh"
codec_log=/data/adb/modules/mmga_v2/components/media/run/daemon.log

mmga_media_session() {
    mmga_track_container
    stage=
    stage_prefix=$1
    evidence_label=$2
    trap mmga_media_cleanup EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
}

mmga_media_cleanup() {
    local status=$?
    trap - EXIT
    trap '' HUP INT TERM
    if [[ ${stage%.*} == "$stage_prefix" && ${stage##*.} =~ ^[[:alnum:]]{8}$ ]]; then
        if same_container && device 10s "$cli --name=$container --user=root run -- /usr/bin/rm -r -- $stage" \
                >>"$out/cleanup.log" 2>&1; then
            printf 'Guest stage removed.\n' >>"$out/cleanup.log"
        else
            status=1
        fi
    fi
    mmga_finish_gpu_guard || status=1
    printf '%s evidence in %s (exit %s)\n' "$evidence_label" "$out" "$status"
    exit "$status"
}

codec_offset() {
    local offset
    offset=$(device 5s "stat -c %d:%i:%s $codec_log") || return 1
    [[ $offset =~ ^[0-9]+:[0-9]+:[0-9]+$ ]] || return 1
    printf '%s\n' "$offset"
}

mmga_codec_log() {
    local begin=$1 end=$2 file=$3 offset length
    if [[ ${begin%:*} != "${end%:*}" || ${begin##*:} -gt ${end##*:} ]]; then
        printf 'MediaCodec log rotated or truncated during the test.\n' >&2
        return 1
    fi
    offset=$(( ${begin##*:} + 1 ))
    length=$(( ${end##*:} - ${begin##*:} ))
    device 8s '/system/bin/sh -s' >"$file" <<ANDROID || return 1
set -eu
test "\$(stat -c %d:%i '$codec_log')" = '${begin%:*}'
tail -c +$offset '$codec_log' | head -c $length
test "\$(stat -c %d:%i '$codec_log')" = '${begin%:*}'
ANDROID
    [[ $(wc -c <"$file") -eq $length ]]
}
