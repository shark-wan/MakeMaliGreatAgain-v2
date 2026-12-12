#!/usr/bin/env bash
set -euo pipefail

if (( $# != 3 )) || [[ ! $2 =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]*$ ]]; then
    printf 'Usage: %s VERIFIED_TERMUX_VA CONTAINER_NAME OUTPUT_DIR\n' "${0##*/}" >&2
    exit 2
fi

source "$(dirname -- "${BASH_SOURCE[0]}")/mmga-v2-module.sh"
mmga_begin_module "$3" mmga-media
mmga_stage_media "$module" "$1" "$2"
suffix=
if [[ -f $module/payload/hevc-p010 ]]; then suffix=-hevc-p010; fi
mmga_finish_module mmga-android-media "$suffix"
