#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/../../.." && pwd)
out=${OUT_DIR:-"$repo/clients/.tmp/browser-avc-$(date -u +%Y%m%dT%H%M%SZ)"}
mkdir -p "$out"
exec python3 "$repo/clients/browser/scripts/run-browser-avc.py" \
  --output "$out" \
  ${FIREFOX_BIN:+--firefox-bin "$FIREFOX_BIN"} \
  ${CHROMIUM_BIN:+--chromium-bin "$CHROMIUM_BIN"}
