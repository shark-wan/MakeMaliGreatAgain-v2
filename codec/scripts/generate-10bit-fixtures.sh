#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
export LC_ALL=C

width=128
height=128
codecs=(hevc-main10.mp4 vp9-profile2.webm av1-main10.mp4)
if [[ ${1-} == --hevc-crop ]]; then
    width=194
    height=130
    codecs=(hevc-main10.mp4)
    shift
fi
if [[ $# != 1 ]]; then
    printf 'usage: %s [--hevc-crop] NEW_FIXTURE_DIRECTORY\n' "$0" >&2
    exit 2
fi
out=$1
mkdir -- "$out"
ffmpeg -version | sed -n '1p' > "$out/ffmpeg-version.txt"
common=(-hide_banner -nostdin -v error -xerror)
chart="nullsrc=size=${width}x${height}:rate=30,format=yuv420p10le"
chart+=",geq=lum='129+101*(gte(X,$((width / 2)))+2*gte(Y,$((height / 2))))+13*N'"
chart+=":cb='167+116*(gte(X,$((width / 4)))+2*gte(Y,$((height / 4))))+7*N'"
chart+=":cr='861-117*(gte(X,$((width / 4)))+2*gte(Y,$((height / 4))))-9*N'"
raw=(-c:v rawvideo -threads:v 1 -f rawvideo)
ffmpeg "${common[@]}" -f lavfi -i "$chart" -frames:v 30 "${raw[@]}" "$out/chart.yuv420p10le"
input=(-f rawvideo -pixel_format yuv420p10le -video_size "${width}x${height}" -framerate 30
       -i "$out/chart.yuv420p10le"
       -vf setparams=range=limited:color_primaries=bt709:color_trc=bt709:colorspace=bt709)

ffmpeg "${common[@]}" "${input[@]}" -c:v libx265 -profile:v main10 -preset ultrafast \
    -x265-params 'lossless=1:pools=none:frame-threads=1:wpp=0:bframes=0:keyint=30:log-level=error' \
    -tag:v hvc1 -movflags +faststart "$out/hevc-main10.mp4"
if [[ $width == 128 ]]; then
    ffmpeg "${common[@]}" "${input[@]}" -c:v libvpx-vp9 -profile:v 2 -lossless 1 \
        -threads 1 -cpu-used 6 -lag-in-frames 0 -g 30 "$out/vp9-profile2.webm"
    ffmpeg "${common[@]}" "${input[@]}" -c:v libaom-av1 -profile:v 0 -aom-params lossless=1 \
        -threads 1 -cpu-used 8 -lag-in-frames 0 -g 30 -movflags +faststart "$out/av1-main10.mp4"
fi
ffmpeg "${common[@]}" "${input[@]}" -pix_fmt p010le "${raw[@]}" "$out/chart.p010le"

charthash=$(sha256sum -- "$out/chart.yuv420p10le")
printf 'codec\tframes\tsoftware\n' > "$out/results.tsv"
for file in "${codecs[@]}"; do
    name=${file%.*}
    case $name in
        hevc-main10) codec=hevc; profile='Main 10'; software=hevc ;;
        vp9-profile2) codec=vp9; profile='Profile 2'; software=vp9 ;;
        av1-main10) codec=av1; profile=Main; software=libdav1d ;;
    esac
    ffprobe -v error -select_streams v:0 -count_frames \
        -show_entries stream=codec_name,profile,pix_fmt,width,height,coded_width,coded_height,nb_read_frames \
        -of default=noprint_wrappers=1 "$out/$file" > "$out/$name.ffprobe.txt"
    for entry in "codec_name=$codec" "profile=$profile" pix_fmt=yuv420p10le \
        "width=$width" "height=$height" nb_read_frames=30; do
        if ! grep -Fxq "$entry" "$out/$name.ffprobe.txt"; then
            printf '%s is missing %s\n' "$name" "$entry" >&2
            exit 1
        fi
    done
    if [[ $width == 194 ]] &&
        ! (grep -Fxq coded_width=208 "$out/$name.ffprobe.txt" &&
           grep -Fxq coded_height=144 "$out/$name.ffprobe.txt"); then
        printf '%s is missing the expected 208x144 coded dimensions\n' "$name" >&2
        exit 1
    fi
    decoded=$(ffmpeg "${common[@]}" -c:v "$software" -i "$out/$file" -map 0:v:0 \
        -fps_mode passthrough -pix_fmt yuv420p10le "${raw[@]}" pipe:1 | sha256sum)
    [[ ${decoded%% *} == "${charthash%% *}" ]] || {
        printf '%s software decode differs from the source chart\n' "$name" >&2
        exit 1
    }
    ffprobe -v error -select_streams v:0 -show_entries stream=time_base,width,height:frame=pts \
        -of json "$out/$file" > "$out/$name.pts.json"
    printf '%s\t30\texact\n' "$name" | tee -a "$out/results.tsv"
done
(
    cd -- "$out"
    sha256sum -- chart.{yuv420p10le,p010le} "${codecs[@]}" > SHA256SUMS
)
