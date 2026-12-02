#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
    printf 'Usage: %s KVM_SSH_DIRECTORY DEBIAN_CHROMIUM_ARCHIVE_DIRECTORY\n' "$0" >&2
    exit 2
fi
guest=$(cd -- "$1" && pwd)
archives=$(cd -- "$2" && pwd)
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../../.." && pwd)
ssh_guest=(
    timeout -k 2s 45s ssh -T -o BatchMode=yes -o ConnectTimeout=5
    -o StrictHostKeyChecking=yes -o IdentitiesOnly=yes -o UpdateHostKeys=no
    -o UserKnownHostsFile="$guest/known_hosts" -i "$guest/id_ed25519"
    -p 40156 mmga@127.0.0.1
)
cd "$repo"
export LC_ALL=C

printf '\n[Debian source archives]\n'
(
    cd "$archives"
    dsc=chromium_156.0.8078.108-1~deb13u1.dsc
    sha256sum "$dsc"
    awk '
        /^Checksums-Sha256:$/ { active = 1; next }
        active && /^[^ ]/ { exit }
        active { print $1 "  " $3 }
    ' "$dsc" | sha256sum --check --strict
)

printf '\n[Repository build inputs]\n'
sha256sum clients/browser/scripts/build-chromium-arm64.sh clients/browser/patches/chromium-*.patch

printf '\n[Guest source patch verification]\n'
for patch_file in clients/browser/patches/chromium-*.patch; do
    printf '%s\n' "$patch_file"
    "${ssh_guest[@]}" \
        'cd "$HOME/chromium-cross/source" && patch --batch --reverse --fuzz=0 --dry-run -p1' \
        <"$patch_file"
done

"${ssh_guest[@]}" 'bash -s' <<'GUEST'
set -euo pipefail
export LC_ALL=C TZ=Asia/Shanghai
cd "$HOME/chromium-cross/source"
build=out/Release
tools=$HOME/mmga-chromium-tools

printf '\n[Guest build inputs]\n'
date -Iseconds
printf 'debian_version='; cat /etc/debian_version
printf 'chromium_version='; dpkg-parsechangelog -S Version
printf 'native_arch='; dpkg --print-architecture
printf 'foreign_arch='; dpkg --print-foreign-architectures
(cd "$tools" && sha256sum scripts/build-chromium-arm64.sh patches/chromium-*.patch)
sha256sum content/common/gpu_pre_sandbox_hook_linux.cc third_party/libphonenumber/BUILD.gn \
    ui/ozone/common/native_pixmap_egl_binding.cc ui/ozone/common/native_pixmap_egl_binding.h \
    ui/ozone/platform/wayland/gpu/wayland_surface_factory.cc "$build/args.gn"
printf '\n[Guest toolchain]\n'
dpkg-query -W -f='${binary:Package}\t${Version}\t${Architecture}\n' \
    clang-22 lld-22 llvm-22 rustc-web libstd-rust-web-dev:amd64 libstd-rust-web-dev:arm64 \
    ninja-build brotli
printf '\n[GN and Ninja]\n'
grep -E '^(deb_build_cpu|host_cpu|clang_version|rustc_version|is_official_build|use_thin_lto|use_(vaapi|v4l2_codec)|mmga_use_system_brotli|proprietary_codecs) = ' "$build/args.gn"
grep -E -m 1 'USE_VAAPI=true .*USE_V4L2_CODEC=false' "$build/toolchain.ninja" \
    | grep -oE 'USE_(VAAPI|V4L2_CODEC)=(true|false)'
grep -E -m 1 '^  command = .*clang\+\+-22 +-MD ' "$build/toolchain.ninja" | cut -c1-120

printf '\n[Patched C++ objects]\n'
for object in \
    obj/content/common/common/gpu_pre_sandbox_hook_linux.o \
    obj/ui/ozone/common/common/native_pixmap_egl_binding.o \
    obj/ui/ozone/platform/wayland/wayland/wayland_surface_factory.o
do
    sha256sum "$build/$object"
    /usr/lib/llvm-22/bin/llvm-bcanalyzer -dump "$build/$object" | awk '
        /<TRIPLE / {
            printf "target_triple="
            for (i=2; i<=NF; ++i) {
                split($i, byte, "=")
                printf "%c", byte[2]+0
            }
            printf "\n"
            modules++
        }
        END { if (modules == 0) exit 1 }
    '
done

printf '\n[Build wrapper and process]\n'
run=$HOME/chromium-resume.uhCBrr7p
cat "$run/run.sh"
if [[ -f $run/exit ]]; then
    printf 'wrapper_exit='; cat "$run/exit"
fi
ps -p 1102,1104,1119,1256 -o pid,ppid,etime,args || true
date -Iseconds
GUEST

printf '\n[Build progress]\n'
"${ssh_guest[@]}" 'sh -s' <evidence/opd2407-acceptance-20261129/chromium-readonly/query.sh
