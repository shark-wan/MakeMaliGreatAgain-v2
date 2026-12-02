#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
source_dir=${MMGA_VULKAN_HEADERS_SOURCE_DIR:-"$project/build/opencl/sources/vulkan-headers"}
fail() { printf 'prepare-vulkan-headers: %s\n' "$*" >&2; exit 1; }
command -v git >/dev/null || fail "git is required"
command -v python3 >/dev/null || fail "python3 is required"

mapfile -t pin < <(python3 - "$project/opencl/sources.lock" <<'PY'
import json
import sys
from pathlib import Path

entry = json.loads(Path(sys.argv[1]).read_text())["buildDependencies"]["vulkanHeaders"]
print(entry["repository"])
print(entry["tag"])
print(entry["commit"])
PY
)
repository=${pin[0]}
tag=${pin[1]}
expected=${pin[2]}

if [[ -e $source_dir ]]; then
    [[ -d $source_dir/.git || -f $source_dir/.git ]] || fail "existing source path has no Git metadata: $source_dir"
    [[ -z $(git -C "$source_dir" status --porcelain --untracked-files=all) ]] || fail "refusing to change a dirty Vulkan-Headers checkout"
    actual=$(git -C "$source_dir" rev-parse HEAD)
    if [[ $actual != "$expected" ]]; then
        git -C "$source_dir" fetch --depth=1 origin "refs/tags/$tag:refs/tags/$tag"
        git -C "$source_dir" checkout --detach "$expected"
    fi
else
    mkdir -p "$(dirname -- "$source_dir")"
    git clone --depth=1 --branch "$tag" "$repository" "$source_dir"
fi

actual=$(git -C "$source_dir" rev-parse HEAD)
[[ $actual == "$expected" ]] || fail "revision mismatch: expected $expected, got $actual"
grep -q "VkPhysicalDeviceShaderFmaFeaturesKHR" "$source_dir/include/vulkan/vulkan_core.h" || fail "pinned header is missing VK_KHR_shader_fma declarations"
printf 'Vulkan-Headers %s (%s) ready at %s\n' "$tag" "$actual" "$source_dir"
