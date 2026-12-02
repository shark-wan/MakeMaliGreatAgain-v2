#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
lock=$root/vaapi/sources.lock
grep -qx 'mesa_branch=adreno-main' "$lock"
grep -qx 'termux_va_commit=8b3bb8dc87c6f018817da731d5642c644a13d39d' "$lock"
grep -qx 'mesa_commit=88bc9c3320a5e58bfebe6874be9a8dfd96c2b977' "$lock"
grep -q 'source_level_rebuild=NOT_PROVEN' "$root/vaapi/evidence/provenance-boundary-20261125.log"
for script in "$root"/vaapi/scripts/*.sh "$root"/vaapi/tests/*.sh; do
    bash -n "$script"
done
if rg -n -g '*.sh' 'r''m -r''f' "$root/vaapi/scripts" "$root/vaapi/tests"; then
    exit 1
fi
printf 'PASS static package checks\n'
