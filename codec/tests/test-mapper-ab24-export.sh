#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
probe="$root/surface/decode-mapper-log.py"
export_run="$root/evidence/mapper-export-opd2407-20261128T120423Z"
decoder_run="$root/evidence/mapper-opd2407-20261128T112228Z"

"$probe" "$export_run/mapper.log" | cmp - "$export_run/mapper.json"
"$probe" "$decoder_run/private.log" | cmp - "$decoder_run/private.json"
"$probe" --ab24-export "$export_run/mapper.log" | jq -e '
    (keys == ["export-rgba-render", "export-rgba-render-cpu"]) and
    (all(.[]; .width == 1920 and .height == 1080 and .fourcc == "AB24" and
        .planes == [{"object_index": 0, "offset_bytes": 0, "pitch_bytes": 7680}])) and
    (."export-rgba-render".objects == [{"size_bytes": 8986624, "modifier": "0x0800000000000351"}]) and
    (."export-rgba-render-cpu".objects == [{"size_bytes": 8294400, "modifier": "0x0000000000000000"}])' >/dev/null

reject() {
    local diagnostic=$1 output status=0
    output=$("$probe" --ab24-export /dev/stdin 2>&1) || status=$?
    if [[ $status != 1 || $output != *"$diagnostic"* ]]; then
        printf 'Expected AB24 rejection %s; got %s: %s\n' "$diagnostic" "$status" "$output" >&2
        return 1
    fi
}

reject 'no AB24 export allocation records' < "$decoder_run/private.log"
sed 's/size=8294400 dev=/size=8294399 dev=/' "$export_run/mapper.log" |
    reject 'allocation does not fit the reported DMA-BUF'
sed 's/5103000000000008$/4101000000000008/' "$export_run/mapper.log" |
    reject 'not an accepted exact AB24 FourCC/modifier pair'
sed '/^export-rgba-render handle_fd=.*readlink=\/dmabuf:/{p;}' "$export_run/mapper.log" |
    reject 'expected one actual extent and one DMA-BUF'
printf 'AB24 export-layout checks PASS\n'
