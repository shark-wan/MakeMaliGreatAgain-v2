#!/usr/bin/env bash
set -euo pipefail
out=${1:?usage: generate-avc-fixture.sh OUT.h264}
source='testsrc2=size=96x96:rate=30'
frames=5
qp=46
color=()
case ${MMGA_FIXTURE_PATTERN:-default} in
  default) ;;
  ahb-gray-chart)
    source="nullsrc=size=96x96:rate=30,geq=lum='32+64*mod(gte(X,48)+2*gte(Y,48)+N,4)':cb=128:cr=128"
    ;;
  yv12-chroma-chart)
    frames=${MMGA_YV12_FRAMES:-5}
    [[ $frames =~ ^([1-9]|[12][0-9]|30)$ ]] || {
      printf 'expected 1 to 30 YV12 frames\n' >&2
      exit 64
    }
    luma="mod(gte(X,64)+2*gte(Y,64)+N,4)"
    chroma="mod(gte(X,32)+2*gte(Y,32)+N,4)"
    # Keep the luma distinct even when a reused slot was last seen one full cycle ago.
    luma_phase=''
    if ((frames > 5)); then
      luma_phase='+N'
    fi
    source="nullsrc=size=128x128:rate=30,format=yuv420p"
    source+=",geq=lum='48+48*$luma$luma_phase':cb='48+48*mod($chroma,2)':cr='208-48*gte($chroma,2)'"
    source+=',setparams=range=limited:color_primaries=bt709:color_trc=bt709:colorspace=bt709'
    qp=18
    color=(-color_range tv -colorspace bt709 -color_primaries bt709 -color_trc bt709)
    ;;
  nv12-chroma-chart)
    luma="mod(gte(X,640)+2*gte(Y,360)+N,4)"
    chroma="mod(gte(X,320)+2*gte(Y,180)+N,4)"
    source="nullsrc=size=1280x720:rate=30,format=yuv420p"
    source+=",geq=lum='48+48*$luma':cb='64+96*mod($chroma,2)':cr='192-96*gte($chroma,2)'"
    source+=',setparams=range=limited:color_primaries=bt709:color_trc=bt709:colorspace=bt709'
    frames=30
    qp=18
    color=(-color_range tv -colorspace bt709 -color_primaries bt709 -color_trc bt709)
    ;;
  *) printf 'unknown MMGA_FIXTURE_PATTERN\n' >&2; exit 64 ;;
esac
ffmpeg -hide_banner -loglevel error -y \
  -f lavfi -i "$source" \
  -frames:v "$frames" -c:v libx264 -profile:v baseline -pix_fmt yuv420p \
  "${color[@]}" -bf 0 -g 1 -qp "$qp" -x264-params 'sei=0:aud=0' \
  -bsf:v h264_mp4toannexb -f h264 "$out"
bytes=$(stat -c %s "$out")
test "$bytes" -gt 0
printf 'fixture=%s bytes=%s\n' "$out" "$bytes"
