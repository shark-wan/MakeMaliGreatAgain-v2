#!/usr/bin/env bash
set -euo pipefail

if (( $# < 1 || $# > 2 )) || [[ $1 == --probe-only && $# != 2 ]]; then
    printf 'Usage: %s {OUTPUT_DIR [MESA_DEB]|--probe-only OUTPUT_BINARY}\n' "${0##*/}" >&2
    exit 2
fi

source "$(dirname -- "${BASH_SOURCE[0]}")/mmga-v2-module.sh"
if [[ $1 == --probe-only ]]; then
    mmga_build_probe "$2"
    exit
fi
mmga_begin_module "$1" mmga-capabilities
mmga_stage_capabilities "$module" "${@:2}"
mmga_finish_module mmga-android-capabilities
