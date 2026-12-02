#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

if [[ $# != 1 ]]; then
    printf 'usage: %s NEW_OUTPUT_DIRECTORY\n' "${0##*/}" >&2
    exit 2
fi
ndk=${ANDROID_NDK_HOME:?set the Android NDK directory}
cc=$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android29-clang
codec=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
[[ -x $cc ]] || { printf 'Android NDK compiler unavailable: %s\n' "$cc" >&2; exit 1; }

mkdir -- "$1"
"$cc" -O2 -Wall -Wextra -Werror -std=c11 \
    -o "$1/hevc-p010-ndk" "$codec/probe/hevc_p010_ndk.c" -lmediandk
(cd -- "$1" && sha256sum -- hevc-p010-ndk > SHA256SUMS)
