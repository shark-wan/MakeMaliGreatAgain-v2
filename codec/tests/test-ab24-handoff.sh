#!/usr/bin/env bash
set -euo pipefail

codec=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
work=$(mktemp -d)
trap 'rm -r -- "$work"' EXIT
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -I"$codec/surface" \
    "$codec/tests/test-ab24-handoff.c" "$codec/surface/ab24-handoff.c" \
    -o "$work/test-ab24-handoff"
"$work/test-ab24-handoff"
printf 'AB24 socket checks PASS\n'
