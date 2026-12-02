#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 3 ]]; then
    printf 'Usage: %s DEBIAN_APT_INPUT_DIRECTORY DEBIAN_KEYRING_DEB CHROMIUM_DSC\n' "$0" >&2
    exit 2
fi
apt_path=$(realpath -- "$1")
keyring_deb=$(realpath -- "$2")
source_dsc=$(realpath -- "$3")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export LC_ALL=C TZ=UTC

verify_sha() {
    printf '%s  %s\n' "$1" "$2" | sha256sum --check --strict
}

release=$apt_path/trixie/InRelease
index=$apt_path/trixie/Packages.xz
gpgv --keyring "$apt_path/debian-archive-keyring.gpg" "$release"
awk '/^(Date|Version):/ { print }' "$release"
read -r index_sha index_size < <(awk '
    /^SHA256:$/ { active=1; next }
    active && /^[^ ]/ { exit }
    active && $3 == "main/binary-arm64/Packages.xz" { print $1, $2 }
' "$release")
[[ $(stat -c '%s' "$index") == "$index_size" ]]
verify_sha "$index_sha" "$index"

record=$(xz -dc -- "$index" | awk '
    BEGIN { RS=""; FS="\n" }
    /^Package: debian-keyring\n/ {
        for (i = 1; i <= NF; i++)
            if ($i ~ /^(Package|Version|Filename|Size|SHA256):/) print $i
    }
')
printf '%s\n' "$record"
read -r keyring_size < <(awk '/^Size: / { print $2 }' <<<"$record")
read -r keyring_sha < <(awk '/^SHA256: / { print $2 }' <<<"$record")
[[ $(stat -c '%s' "$keyring_deb") == "$keyring_size" ]]
verify_sha "$keyring_sha" "$keyring_deb"
dpkg-deb --extract "$keyring_deb" "$work"

gpgv --status-fd 1 --keyring "$work/usr/share/keyrings/debian-keyring.gpg" "$source_dsc"
cd -- "$(dirname -- "$source_dsc")"
sha256sum -- "$(basename -- "$source_dsc")"
awk '
    /^Checksums-Sha256:$/ { active=1; next }
    active && /^[^ ]/ { exit }
    active { print $1 "  " $3 }
' "$source_dsc" | sha256sum --check --strict
