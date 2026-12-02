#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
grep -Fq 'AMediaCodec_createCodecByName' "$root/probe/mtk_avc_probe.c"
grep -Fq 'c2.mtk.avc.decoder' "$root/probe/mtk_avc_probe.c"
grep -Fq 'presentationTimeUs' "$root/probe/mtk_avc_probe.c"
grep -Fq 'color-format' "$root/probe/mtk_avc_probe.c"
grep -Fq 'aarch64-linux-android29' "$root/scripts/build-mtk-avc-probe.sh"
grep -Fq 'mmga-media-20261125' "$root/scripts/run-mtk-avc-probe.sh"
bash -n "$root/scripts/build-mtk-avc-probe.sh" \
  "$root/scripts/generate-avc-fixture.sh" \
  "$root/scripts/run-mtk-avc-probe.sh"
echo 'probe source and scripts: static checks PASS'
