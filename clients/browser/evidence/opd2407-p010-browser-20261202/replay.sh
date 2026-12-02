#!/usr/bin/env bash
set -euo pipefail

if (( $# > 1 )); then
    printf 'Usage: %s [avc.mp4]\n' "$0" >&2
    exit 2
fi

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
scripts="$here/../../scripts"
reports="$here/../../../../evidence/opd2407-v2-release-20261202/media"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

(cd -- "$here" && sha256sum -c SHA256SUMS)
fixture=${1:-"$work/avc.mp4"}
if (( $# == 0 )); then
    ffmpeg -hide_banner -loglevel error -f lavfi -i testsrc2=size=640x360:rate=30 \
        -frames:v 300 -c:v libx264 -threads 2 -profile:v baseline -pix_fmt yuv420p \
        -bf 0 -g 30 -movflags +faststart "$fixture"
fi
printf '%s  %s\n' 7edf461425e1e8113fe4a44887fe141f388392e42a6a2ce4470937ec4cf9c6cb "$fixture" | sha256sum -c -

cp -r -- "$here/chrome" "$here/firefox" "$work/"
gzip -dc -- "$work/firefox/firefox.stderr.log.gz" > "$work/firefox/firefox.stderr.log"
export PYTHONDONTWRITEBYTECODE=1
chrome_status=0
python3 "$scripts/verify-mmga-v2-chrome.py" "$work/chrome" || chrome_status=$?
if (( chrome_status != 1 )); then
    printf 'Unexpected Chrome verifier status %s\n' "$chrome_status" >&2
    exit 1
fi
sed -E 's|(file:///run/mmga-droidspaces-desktop/wayland/)mmga-chromium\.[a-z0-9]+(/avc.html)|\1<test-profile>\2|g' \
    "$work/chrome/acceptance.json" | diff -u -- "$reports/chrome/acceptance.json" -

python3 "$scripts/verify-mmga-v2-firefox.py" "$fixture" "$work/firefox"
diff -u -- "$reports/firefox/acceptance.json" "$work/firefox/acceptance.json"
printf 'Chrome expected failure and Firefox pass match the release records.\n'
