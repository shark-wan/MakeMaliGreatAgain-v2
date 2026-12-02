#!/usr/bin/env bash
# Exercise the packaged Debian VA-API bridge against a caller-owned Android daemon.
set -euo pipefail
export LC_ALL=C

codecs=(avc hevc vp9 av1)
frame_count=30
width=1280
height=720
frame_bytes=$((width * height * 3 / 2))

usage() {
    printf 'usage: %s generate FIXTURE_DIR\n' "$0" >&2
    printf '       %s run SOCKET FIXTURE_DIR RESULT_DIR [MMGA_VAAPI_WRAPPER]\n' "$0" >&2
    exit 2
}

configure_codec() {
    case "$1" in
        avc) native=h264; software=h264; format=h264; extension=h264; profile=High ;;
        hevc) native=hevc; software=hevc; format=hevc; extension=hevc; profile=Main ;;
        vp9) native=vp9; software=vp9; format=ivf; extension=ivf; profile='Profile 0' ;;
        av1) native=av1; software=libdav1d; format=ivf; extension=ivf; profile=Main ;;
    esac
    fixture=$fixtures/$1.$extension
    input=(-f "$format")
    if [[ $format != ivf ]]; then
        input+=(-framerate 30)
    fi
}

generate() {
    local codec entry
    local -a encoder
    mkdir -- "$fixtures"
    ffmpeg -version | sed -n '1p' > "$fixtures/ffmpeg-version.txt"
    for codec in "${codecs[@]}"; do
        configure_codec "$codec"
        case "$codec" in
            avc) encoder=(-c:v libx264 -profile:v high -preset veryfast -threads 1 -bf 0 -g 30) ;;
            hevc) encoder=(-c:v libx265 -profile:v main -preset ultrafast
                           -x265-params 'pools=none:frame-threads=1:wpp=0:bframes=0:keyint=30:log-level=error') ;;
            vp9) encoder=(-c:v libvpx-vp9 -profile:v 0 -threads 1 -cpu-used 6 -lag-in-frames 0 -g 30) ;;
            av1) encoder=(-c:v libaom-av1 -profile:v 0 -threads 1 -cpu-used 8 -lag-in-frames 0 -g 30) ;;
        esac
        ffmpeg -hide_banner -nostdin -loglevel error -f lavfi \
            -i "testsrc2=size=${width}x${height}:rate=30" -frames:v "$frame_count" \
            -pix_fmt yuv420p "${encoder[@]}" -f "$format" "$fixture"
        ffprobe -v error "${input[@]}" -select_streams v:0 -count_frames \
            -show_entries stream=codec_name,profile,pix_fmt,width,height,nb_read_frames \
            -of default=noprint_wrappers=1 "$fixture" > "$fixtures/$codec.ffprobe.txt"
        for entry in "codec_name=$native" "profile=$profile" 'pix_fmt=yuv420p' \
            "width=$width" "height=$height" "nb_read_frames=$frame_count"; do
            if ! grep -Fxq "$entry" "$fixtures/$codec.ffprobe.txt"; then
                printf '%s: generated fixture missing %s\n' "$codec" "$entry" >&2
                return 1
            fi
        done
        (cd -- "$fixtures" && sha256sum -- "${fixture##*/}") >> "$fixtures/SHA256SUMS"
    done
}

decode() {
    local directory=$1 mode=$2
    shift 2
    local status=0
    timeout --kill-after=2s "${seconds}s" "$@" \
        > "$directory/$mode.framemd5" 2> "$directory/$mode.log" || status=$?
    printf '%s\n' "$status" > "$directory/$mode.exit"
    return "$status"
}

frame_checksums() {
    local directory=$1 mode=$2
    awk -F, -v frames="$frame_count" -v bytes="$frame_bytes" '
        /^0,/ {
            gsub(/[[:space:]]/, "", $5)
            gsub(/[[:space:]]/, "", $6)
            if (NF != 6 || $5 != bytes || length($6) != 32 || $6 !~ /^[[:xdigit:]]+$/)
                invalid = 1
            print $5 "\t" $6
            count++
        }
        END { if (invalid || count != frames) exit 1 }
    ' "$directory/$mode.framemd5" > "$directory/$mode.checksums.tsv"
}

run_codec() {
    local codec=$1 directory=$results/$1
    local -a common=(-hide_banner -nostdin -loglevel verbose -xerror)
    local -a sink=(-c:v rawvideo -threads:v 1 -fps_mode passthrough -f framemd5 pipe:1)
    configure_codec "$codec"
    mkdir -- "$directory"

    if [[ ! -f $fixture ]]; then
        result=missing-fixture
        return
    fi
    sha256sum -- "$fixture" > "$directory/fixture.sha256"
    if ! decode "$directory" software ffmpeg "${common[@]}" "${input[@]}" \
        -c:v "$software" -i "$fixture" -map 0:v:0 -vf format=nv12 "${sink[@]}"; then
        result=software-error
    elif ! frame_checksums "$directory" software; then
        result=software-frames-invalid
    elif ! decode "$directory" vaapi "$wrapper" "$socket" ffmpeg "${common[@]}" \
        -vaapi_device "$device" -hwaccel vaapi -hwaccel_output_format vaapi \
        "${input[@]}" -c:v "$native" -i "$fixture" -map 0:v:0 \
        -vf hwdownload,format=nv12 "${sink[@]}"; then
        result=vaapi-error
    elif ! frame_checksums "$directory" vaapi; then
        result=vaapi-frames-invalid
    elif ! cmp -s "$directory/software.checksums.tsv" "$directory/vaapi.checksums.tsv"; then
        result=checksum-mismatch
    else
        result=pass
    fi
}

run_matrix() {
    local codec result failed=0
    [[ -d $fixtures ]] || { printf 'missing fixture directory: %s\n' "$fixtures" >&2; return 2; }
    [[ $socket == /* && -S $socket ]] || { printf 'VA socket unavailable: %s\n' "$socket" >&2; return 2; }
    command -v -- "$wrapper" >/dev/null || { printf 'VA wrapper unavailable: %s\n' "$wrapper" >&2; return 2; }
    [[ $seconds =~ ^[1-9][0-9]{0,2}$ ]] || { printf 'invalid decode timeout: %s\n' "$seconds" >&2; return 2; }
    case ${MMGA_VAAPI_CODEC:-} in
        '') ;;
        avc|hevc|vp9|av1) codecs=("$MMGA_VAAPI_CODEC") ;;
        *) printf 'unknown codec: %s\n' "$MMGA_VAAPI_CODEC" >&2; return 2 ;;
    esac
    mkdir -- "$results"
    {
        printf 'socket=%s\ndevice=%s\nwrapper=%s\ntimeout_seconds=%s\n' "$socket" "$device" "$wrapper" "$seconds"
        ffmpeg -version | sed -n '1p'
    } > "$results/environment.txt"
    printf 'codec\tresult\n' > "$results/results.tsv"
    for codec in "${codecs[@]}"; do
        run_codec "$codec"
        printf '%s\t%s\n' "$codec" "$result" | tee -a "$results/results.tsv"
        if [[ $result != pass ]]; then
            failed=1
        fi
    done
    return "$failed"
}

case ${1:-} in
    generate)
        [[ $# -eq 2 ]] || usage
        fixtures=$2
        generate
        ;;
    run)
        [[ $# -eq 4 || $# -eq 5 ]] || usage
        socket=$2
        fixtures=$3
        results=$4
        wrapper=${5:-mmga-vaapi}
        device=${MMGA_VAAPI_DEVICE:-/dev/mali0}
        seconds=${MMGA_VAAPI_TIMEOUT_SECONDS:-20}
        run_matrix
        ;;
    *) usage ;;
esac
