#!/usr/bin/env bash
set -euo pipefail

if (( $# != 2 )); then
    printf 'Usage: %s VERIFIED_MALI.ko OUTPUT_DIR\n' "${0##*/}" >&2
    exit 2
fi

source "$(dirname -- "${BASH_SOURCE[0]}")/mmga-v2-module.sh"
mmga_begin_module "$2" mmga-kbase-opd2407
mmga_stage_kbase "$module" "$1"
mmga_finish_module mmga-kbase-opd2407
