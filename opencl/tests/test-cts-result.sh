#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
classify="$project/opencl/scripts/classify-cts-result.sh"
command=/tmp/mmga-cts-test/test_buffers

expect() {
    local expected=$1 status=$2 json=$3 actual
    actual=$(bash "$classify" "$command" buffer_fill_int "$status" <<< "$json" 2>/dev/null) ||
        actual=invalid
    if [[ $actual != "$expected" ]]; then
        printf 'expected %s, got %s (exit %s): %s\n' "$expected" "$actual" "$status" "$json" >&2
        exit 1
    fi
}

result() {
    printf '{"cmd":"%s","results":{%s}}' "$command" "$1"
}

expect pass 0 "$(result '"buffer_fill_int":"pass"')"
expect fail 1 "$(result '"buffer_fill_int":"fail"')"
expect fail 1 "$(result '"buffer_fill_int":"fail","sub_buffers_read_write":"fail"')"
expect skip 0 "$(result '"buffer_fill_int":"skip"')"
expect skip 0 "$(result '"buffer_fill_int":"skip","sub_buffers_read_write":"skip"')"
expect invalid 1 "$(result '"buffer_fill_int":"pass"')"
expect invalid 0 "$(result '"buffer_fill_int":"fail"')"
expect invalid 1 "$(result '"buffer_fill_int":"skip"')"
expect invalid 124 "$(result '"buffer_fill_int":"fail"')"
expect invalid 0 "$(result '"buffer_fill_int":"pass","sub_buffers_read_write":"pass"')"
expect invalid 0 "$(result '"buffer_fill_int":"skip","sub_buffers_read_write":"pass"')"
expect invalid 0 "$(result '"sub_buffers_read_write":"skip"')"
expect invalid 0 "$(result '"buffer_fill_int":"unsupported"')"
expect invalid 0 '{"cmd":"/tmp/other/test_buffers","results":{"buffer_fill_int":"pass"}}'
expect invalid 0 '{"results":["pass"]}'
expect invalid 0 '{"results":'
expect invalid 0 "$(result '"buffer_fill_int":"pass"') null"
expect invalid 0 ''

printf '%s\n' 'CTS JSON classification: 18 checks passed'
