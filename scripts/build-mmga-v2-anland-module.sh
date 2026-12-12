#!/usr/bin/env bash
set -euo pipefail

if (( $# != 2 )); then
    printf 'Usage: %s VERIFIED_ANLAND_JNI_DIR OUTPUT_DIR\n' "${0##*/}" >&2
    exit 2
fi

source "$(dirname -- "${BASH_SOURCE[0]}")/mmga-v2-module.sh"
mmga_begin_module "$2" mmga-anland
mmga_stage_anland "$module" "$1"
mmga_finish_module mmga-android-anland
