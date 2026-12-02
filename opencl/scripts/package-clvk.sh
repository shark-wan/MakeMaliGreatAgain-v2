#!/usr/bin/env bash
set -euo pipefail
umask 022

[[ $# == 3 ]] || { printf 'Usage: %s CLVK_LIBRARY CLVK_SOURCE OUTPUT.deb\n' "$0" >&2; exit 2; }
project=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
library=$1
source_dir=$2
output=$3
revision=${CLVK_DEB_REVISION:-1}

fail() { printf 'package-clvk: %s\n' "$*" >&2; exit 1; }
[[ -r $library && $output == *.deb && ! -e $output ]] ||
    fail 'supply a readable clvk library and a new .deb output path'
[[ $revision =~ ^[1-9][0-9]*$ ]] || fail 'CLVK_DEB_REVISION must be a positive integer'

export LC_ALL=C
elf_header=$(readelf -hW "$library")
grep -Eq 'Machine:[[:space:]]+AArch64$' <<< "$elf_header" &&
    grep -Eq 'Type:[[:space:]]+DYN' <<< "$elf_header" || fail 'clvk library must be an AArch64 DSO'
elf_dynamic=$(readelf -dW "$library")
if grep -Eq 'RPATH|RUNPATH' <<< "$elf_dynamic"; then
    fail 'clvk library contains an embedded library search path'
fi
exports=$(LC_ALL=C readelf --dyn-syms -W "$library")
grep -Eq 'GLOBAL.*clGetExtensionFunctionAddress(@@OPENCL_1.0)?$' <<< "$exports" ||
    fail 'clvk library lacks its OpenCL ICD entry point'

read -r runtime_commit runtime_epoch < <(python3 -c '
import datetime, json, sys
runtime = json.load(sys.stdin)["runtime"]
print(runtime["commit"], int(datetime.datetime.fromisoformat(runtime["commitDate"]).timestamp()))
' < "$project/opencl/sources.lock")
if [[ -e $source_dir/.git ]]; then
    [[ $(git -C "$source_dir" rev-parse HEAD) == "$runtime_commit" ]] ||
        fail 'clvk source checkout does not match sources.lock'
fi
checksum=$(sha256sum < "$library" | cut -d' ' -f1)
[[ $checksum == "${EXPECTED_CLVK_SHA256:-$checksum}" ]] || fail 'input DSO SHA-256 mismatch'
vendor=/usr/lib/aarch64-linux-gnu/mmga/libclvk.so
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
docs=$work/usr/share/doc/mmga-clvk
mkdir -p "$work/DEBIAN" "$work/etc/OpenCL/vendors" "$docs"
chmod 0755 "$work"
install -D -m 0644 -- "$library" "$work$vendor"
printf '%s\n' "$vendor" > "$work/etc/OpenCL/vendors/mmga-clvk.icd"
printf '%s\n' /etc/OpenCL/vendors/mmga-clvk.icd > "$work/DEBIAN/conffiles"
cat > "$work/DEBIAN/control" <<EOF
Package: mmga-clvk
Version: 3.0+git${runtime_commit:0:12}-$revision
Architecture: arm64
Maintainer: MakeMaliGreatAgain
Depends: ocl-icd-libopencl1, libvulkan1 (>= 1.4.309), libc6 (>= 2.41), libstdc++6 (>= 14), libgcc-s1, zlib1g, libzstd1, liblzma5
Description: OpenCL ICD for Vulkan using clvk and the in-process clspv compiler
EOF
install -m 0644 -- "$project/opencl/sources.lock" "$docs/sources.lock"
install -m 0644 -- "$source_dir/LICENSE" "$docs/copyright"
install -m 0644 -- "$source_dir/external/OpenCL-Headers/LICENSE" "$docs/OpenCL-Headers-LICENSE"
install -m 0644 -- "$source_dir/external/SPIRV-Headers/LICENSE" "$docs/SPIRV-Headers-LICENSE"
cp -R -- "$source_dir/external/SPIRV-Headers/LICENSES" "$docs/SPIRV-Headers-LICENSES"
install -m 0644 -- "$source_dir/external/SPIRV-LLVM-Translator/LICENSE.TXT" "$docs/SPIRV-LLVM-Translator-LICENSE"
install -m 0644 -- "$source_dir/external/SPIRV-Tools/LICENSE" "$docs/SPIRV-Tools-LICENSE"
install -m 0644 -- "$source_dir/external/clspv/LICENSE" "$docs/clspv-LICENSE"
install -m 0644 -- "$source_dir/external/clspv/third_party/llvm/LICENSE.TXT" "$docs/LLVM-LICENSE"
install -m 0644 -- "$source_dir/external/clspv/third_party/llvm/libclc/LICENSE.TXT" "$docs/libclc-LICENSE"
printf '%s  %s\n' "$checksum" "$vendor" > "$docs/vendor.sha256"

export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-$runtime_epoch}
find "$work" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
dpkg-deb --build --root-owner-group -Zzstd "$work" "$output"
