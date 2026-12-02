#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail
export LC_ALL=C

if [[ $# != 1 ]]; then
    printf 'usage: %s NEW_FIXTURE_DIR\n' "$0" >&2
    exit 2
fi
mkdir -- "$1"
cd -- "$1"

source=testsrc2=size=160x96:rate=30:duration=8
common=(ffmpeg -hide_banner -nostdin -loglevel error -xerror)
encoder=(-an -c:v libaom-av1 -cpu-used 6 -threads 2 -g 120)
alternate_refs=(-b:v 90k -lag-in-frames 32 -auto-alt-ref 1 -passlogfile altref)
"${common[@]}" -f lavfi -i "$source" "${encoder[@]}" "${alternate_refs[@]}" \
    -pass 1 -f null /dev/null
"${common[@]}" -f lavfi -i "$source" "${encoder[@]}" "${alternate_refs[@]}" \
    -pass 2 altref.mp4
"${common[@]}" -f lavfi -i "$source" -vf noise=alls=24:allf=t+u:all_seed=12345 \
    "${encoder[@]}" -lag-in-frames 0 -auto-alt-ref 0 -crf 28 -b:v 0 \
    -denoise-noise-level 24 grain.mp4

expected_frames=240
frame_bytes=$((160 * 96 * 3 / 2))
printf 'fixture\twidth\theight\tframes\thidden\tshow_existing\tapply_grain\n' > fixtures.tsv
for name in altref grain; do
    ffmpeg -hide_banner -nostdin -loglevel info -xerror -i "$name.mp4" \
        -map 0:v:0 -c copy -bsf:v trace_headers -f null - > /dev/null 2> "$name.obu.log"
    "${common[@]}" -c:v libdav1d -i "$name.mp4" -pix_fmt nv12 -f rawvideo "$name.nv12"
    "${common[@]}" -c:v libdav1d -filmgrain 0 -i "$name.mp4" \
        -pix_fmt nv12 -f rawvideo "$name.clean.nv12"
    for output in "$name.nv12" "$name.clean.nv12"; do
        [[ $(stat -c %s "$output") == "$((expected_frames * frame_bytes))" ]]
    done
    read -r hidden existing grain < <(awk '
        $NF == 0 && / show_frame +[01]+ = / { ++hidden }
        $NF == 1 && / show_existing_frame +[01]+ = / { ++existing }
        $NF == 1 && / apply_grain +[01]+ = / { ++grain }
        END { print hidden + 0, existing + 0, grain + 0 }
    ' "$name.obu.log")
    if [[ $name == altref ]]; then
        ((hidden > 0 && existing > 0 && grain == 0))
        cmp "$name.nv12" "$name.clean.nv12"
    else
        ((hidden == 0 && existing == 0 && grain == expected_frames))
        if cmp -s "$name.nv12" "$name.clean.nv12"; then
            printf 'grain clip matches the decode with grain disabled\n' >&2
            exit 1
        fi
    fi
    printf '%s\t160\t96\t%s\t%s\t%s\t%s\n' "$name" "$expected_frames" \
        "$hidden" "$existing" "$grain" >> fixtures.tsv
done

sha256sum -- altref.mp4 altref.nv12 altref.clean.nv12 grain.mp4 grain.nv12 grain.clean.nv12 \
    > SHA256SUMS
cat fixtures.tsv
