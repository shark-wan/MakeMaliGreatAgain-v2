#!/usr/bin/env bash
set -euo pipefail

vaapi_repo_root() {
    local here
    here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
    cd "$here/../.." && pwd
}

lock_value() {
    local key=$1 file=${2:-$VAAPI_SOURCES_LOCK}
    local value
    value=$(sed -n "s/^${key}=//p" "$file")
    [[ -n $value ]] || { printf 'missing %s in %s\n' "$key" "$file" >&2; return 1; }
    printf '%s\n' "$value"
}

sha256_file() {
    sha256sum "$1" | cut -d' ' -f1
}

build_id() {
    readelf -n "$1" | sed -n 's/^[[:space:]]*Build ID: //p' | head -1
}
