#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 7 ]]; then
    echo "Usage: $0 KERNEL_SRC KERNEL_OUT CLANG_BIN DEVICE_BTF DSEXT_ELF STOCK_MALI_KO NEW_OUTPUT_DIR" >&2
    exit 2
fi

kernel_src=$(realpath -e "$1")
kernel_out=$(realpath -e "$2")
clang_bin=$(realpath -e "$3")
device_btf=$(realpath -e "$4")
dsext_elf=$(realpath -e "$5")
stock_mali=$(realpath -e "$6")
output=$(realpath -m "$7")
module_src=$(cd -- "$(dirname -- "$0")/../kernel/opd2407-mali-pidns" && pwd)

printf '%s  %s\n' \
    3a53a0d82c5e032f41195066ff355303d32a8209ddeb9e0a50475e2bb833080e "$device_btf" \
    c3aab600aee95f9bec27a1fdcbee1f9488bcfc459c982be2a2aaa4a7f44b877f "$dsext_elf" \
    de21419f26644dd96a182881d4c1bcc1a98cc568b19c654526deea6a35fa347f "$stock_mali" |
    sha256sum --check

mkdir -- "$output"
cp -- "$module_src/Makefile" "$module_src/mmga_mali_pidns.c" "$output/"
modprobe --show-exports "$stock_mali" >"$output/vendor-exports.tsv"
awk '$1 == "0xf68afb56" && $2 == "kbase_sync_single_for_cpu" {
    printf "%s\t%s\tmali_kbase_mt6897_r44\tEXPORT_SYMBOL\t\n", $1, $2
}' "$output/vendor-exports.tsv" >"$output/vendor.symvers"
test -s "$output/vendor.symvers"

PATH="$clang_bin:$PATH" make -C "$kernel_src" O="$kernel_out" M="$output" \
    ARCH=arm64 LLVM=1 LLVM_IAS=1 KBUILD_EXTRA_SYMBOLS="$output/vendor.symvers" \
    modules 2>&1 | tee "$output/build.log"

# A module's split BTF is specific to the base kernel's complete type-ID table.
# The prepared tree supplies the ABI-compatible build inputs for this module.
"$clang_bin/llvm-objcopy" --remove-section=.BTF --remove-section=.BTF.ext \
    "$output/mmga_mali_pidns.ko"

python3 "$module_src/verify.py" "$output/mmga_mali_pidns.ko" \
    "$kernel_out/vmlinux" "$device_btf" "$dsext_elf" "$output/vendor-exports.tsv" |
    tee "$output/verification.log"

(cd -- "$output" && sha256sum mmga_mali_pidns.ko) | tee "$output/verified.sha256"
