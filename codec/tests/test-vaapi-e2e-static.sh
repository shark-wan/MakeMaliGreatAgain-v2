#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
script=$root/scripts/run-vaapi-e2e.sh
bash -n "$script"
grep -Fq 'TERMUX_VA_GPU_BACKEND=sw' "$script"
grep -Fq 'LD_PRELOAD="$shim"' "$script"
grep -Fq -- '-hwaccel_output_format vaapi' "$script"
grep -Fq 'decode-720.frame-count.txt' "$script"
grep -Fq -- '-profile:v main' "$script"
grep -Fq -- '-profile:v high' "$script"
grep -Fq -- '-profile:v constrained_baseline' "$script"
grep -Fq 'Failed to end picture encode' "$script"
grep -Fq 'termux-va socket is not ready' "$script"
echo 'VA-API E2E wrapper: static checks PASS'
