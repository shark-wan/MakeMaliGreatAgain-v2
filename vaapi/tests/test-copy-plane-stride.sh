#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 1 ]]; then
    printf 'usage: %s PATCHED_MESA_SOURCE\n' "$0" >&2
    exit 2
fi

tests=$(cd "$(dirname "$0")" && pwd)
probe=$(mktemp)
trap 'rm -f -- "$probe"' EXIT
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror \
    -I "$1/src/gallium/frontends/va" \
    "$tests/test-copy-plane-stride.c" -o "$probe"
"$probe"
printf 'PASS compact and padded NV12 plane copies\n'
