#!/usr/bin/env bash
set -euo pipefail

if (( $# != 5 )); then
    printf 'Usage: %s VERIFIED_MALI.ko VERIFIED_ANLAND_JNI_DIR VERIFIED_TERMUX_VA MESA_DEB OUTPUT_DIR\n' "${0##*/}" >&2
    exit 2
fi

source "$(dirname -- "${BASH_SOURCE[0]}")/mmga-v2-module.sh"
mmga_begin_module "$5" mmga-v2
mmga_stage_capabilities "$module/components/capabilities" "$4"
mmga_stage_kbase "$module/components/kbase" "$1" >&2
mmga_stage_anland "$module/components/anland" "$2"
mmga_stage_media "$module/components/media" "$3" mmga-v2
install -m 644 "$android/mmga-v2"/{lifecycle.sh,module.prop} "$module/"
install -m 755 "$android/mmga-v2"/{boot-completed.sh,service.sh} "$module/"
mmga_finish_module mmga-opd2407-kernelsu
