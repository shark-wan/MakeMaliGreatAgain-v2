#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d /tmp/mmga-media-test-probe.XXXXXX)
trap 'find "$work" -type f -delete; rmdir "$work" 2>/dev/null || true' EXIT
"$root/scripts/generate-avc-fixture.sh" "$work/fixture.h264"
"$root/scripts/build-mtk-avc-probe.sh"
grep -q 'AMediaCodec_createCodecByName' "$root/probe/mtk_avc_probe.c"
grep -q 'c2.mtk.avc.decoder' "$root/probe/mtk_avc_probe.c"
python3 - "$work/fixture.h264" <<'PY'
import sys
p=open(sys.argv[1],'rb').read()
print('fixture_bytes',len(p),'start_codes',p.count(b'\x00\x00\x01'))
assert p.count(b'\x00\x00\x01') >= 6
PY

python3 - "$root/surface/surface_reader_probe.c" <<'FENCE_CHECK'
import pathlib
import sys

source = pathlib.Path(sys.argv[1]).read_text()
required = [
    'FENCE_ABSENT', 'FENCE_ERROR', 'FENCE_SIGNALED',
    'if (fd < 0)', 'return FENCE_ABSENT;',
    'struct sync_file_info *info = sync_file_info(fd);',
    'if (!info)', 'return FENCE_ERROR;',
    'if (sync_status < 0)', 'if (sync_status == 1)',
    'if (acquire_state == FENCE_SIGNALED)',
    'if (acquire_state != FENCE_SIGNALED && acquire_state != FENCE_ABSENT)',
]
missing = [token for token in required if token not in source]
assert not missing, f'missing fence markers: {missing}'
gate = source.index('if (acquire_state != FENCE_SIGNALED')
assert gate < source.index('AImage_getWidth(image'), 'fence gate precedes image metadata'
assert source.find('inspect_buffer(tag, image', gate) >= 0, 'buffer inspection remains after fence gate'
assert 'if (fence_ok >= 0)' not in source, '-1 must not increment valid_fences'
assert 'sync_recheck_error' in source and 'sync_recheck_status' in source, 'poll wakeup must recheck sync status'
print('fence three-state/static ownership checks PASS')
FENCE_CHECK
