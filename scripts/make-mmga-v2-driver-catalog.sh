#!/usr/bin/env bash
set -euo pipefail

if (( $# != 1 )); then
    printf 'Usage: %s MESA_DEB\n' "${0##*/}" >&2
    exit 2
fi

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
deb=$(realpath -e -- "$1")
fail() { printf '%s\n' "$*" >&2; exit 1; }
package=$(dpkg-deb -f "$deb" Package)
arch=$(dpkg-deb -f "$deb" Architecture)
version=$(dpkg-deb -f "$deb" Version)
depends=$(dpkg-deb -f "$deb" Depends)
[[ $package == mmga-mesa-wayland && $arch == arm64 && $version =~ ^27\.[0-9]+\.[0-9]+~devel\+git[0-9a-f]{12}-[0-9]+$ ]] ||
    fail 'Expected an MMGA Mesa 27 ARM64 package.'
[[ $depends =~ (^|,\ )libc6\ \(\>=\ 2\.43\)($|,) ]] ||
    fail 'Expected an MMGA Mesa 27 package built against Ubuntu 26.04 ARM64.'
filename=${deb##*/}
[[ $filename == "${package}_${version}_${arch}.deb" ]] || fail 'Package filename does not match its control metadata.'

inputs=$(dpkg-deb --fsys-tarfile "$deb" | tar -xO ./usr/share/doc/mmga-mesa-wayland/BUILD-INPUTS.txt)
commit=$(printf '%s\n' "$inputs" | sed -n 's/^mesa_commit=//p')
[[ $commit =~ ^[0-9a-f]{40}$ && $version == *"+git${commit:0:12}-"* ]] ||
    fail 'Mesa package has inconsistent Git provenance.'
[[ $inputs == *'-Dpanfrost-kmds=kbase'* && $inputs == *'-Dpanfrost-rust=true'* ]] ||
    fail 'Expected a Mesa build with Kbase and Kraid.'
digest=$(sha256sum -- "$deb")
digest=${digest%% *}
icd_digest=$(dpkg-deb --fsys-tarfile "$deb" |
    tar -xO ./opt/mmga/mesa-27/lib/aarch64-linux-gnu/libvulkan_panfrost.so | sha256sum)
icd_digest=${icd_digest%% *}

awk -F '\t' -v commit="$commit" -v version="$version" -v filename="$filename" \
    -v digest="$digest" -v icd_digest="$icd_digest" '
    BEGIN { print "# mmga-driver-catalog-v1" }
    $0 !~ /^#/ && NF == 7 && $1 == commit {
        printf "%s\t%s\t%s\t%s\t%s\taarch64\tubuntu-26.04\tglibc-2.43\t%s\t%s\t%s\t%s\t%s\t%s\n",
            $2, $3, $4, $5, $6, commit, version, filename, digest, icd_digest, $7
        matching++
    }
    END { exit (matching == 0) }
' "$repo/android/mmga-capabilities/driver-targets.tsv" ||
    fail "No observed hardware target for Mesa $commit."
