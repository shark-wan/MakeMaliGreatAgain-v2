#!/usr/bin/env bash
# Upgrade one managed package in a verified KDE rootfs on Kubuntu.
set -euo pipefail

if [[ $# != 5 ]]; then
    printf 'Usage: %s mmga-clvk|mmga-vaapi BASE_TAR_ZST BASE_SHA256 ARM64_DEB NEW_OUTPUT_DIRECTORY\n' "${0##*/}" >&2
    exit 2
fi
name=$1
base=$(realpath -e -- "$2")
expected_base=$3
package=$(realpath -e -- "$4")
out=$(realpath -m -- "$5")
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

info_files=(list md5sums)
case $name in
    mmga-clvk)
        runtime_sha=/usr/share/doc/mmga-clvk/vendor.sha256
        info_files+=(conffiles)
        ;;
    mmga-vaapi)
        runtime_sha=/usr/share/doc/mmga-vaapi/runtime.sha256
        ;;
    *) die "unsupported package: $name" ;;
esac
[[ $expected_base =~ ^[[:xdigit:]]{64}$ ]] || die 'invalid base SHA-256'
[[ $(sha256sum <"$base" | cut -d' ' -f1) == "${expected_base,,}" ]] ||
    die 'base SHA-256 mismatch'
[[ $(dpkg-deb -f "$package" Package) == "$name" &&
   $(dpkg-deb -f "$package" Architecture) == arm64 ]] ||
    die "expected an $name ARM64 package"
version=$(dpkg-deb -f "$package" Version)

mkdir -- "$out"
stage=$(mktemp -d "$out/stage.XXXXXXXX")
root=$stage/root
archive=$stage/mmga-rootfs-debian13-arm64.tar
mkdir -- "$root"
zstd -dc -- "$base" >"$archive"
# Use a disposable view for dpkg. The original tar provides all metadata
# outside the files explicitly replaced below.
tar --no-same-owner --exclude=./dev --exclude=./proc --exclude=./sys \
    -xf "$archive" -C "$root"
mkdir -p -- "$root/dev" "$root/proc"
db=$root/var/lib/dpkg
old_version=$(dpkg-query --admindir="$db" -W -f='${Version}' "$name")
package_list=$db/info/$name.list
vaapi_link=/usr/lib/aarch64-linux-gnu/mmga-vaapi/dri/termuxva_drv_video.so
dpkg --compare-versions "$version" gt "$old_version" || die "expected a $name upgrade from $old_version"
cp -- "$package_list" "$stage/previous-paths"
if [[ $name == mmga-vaapi ]]; then
    [[ $(readlink "$root$vaapi_link") == libgallium_drv_video.so ]] ||
        die 'unexpected base VA module symlink'
fi
[[ ! -e $root/tmp/mmga-upgrade.deb && ! -L $root/tmp/mmga-upgrade.deb ]] ||
    die 'unexpected package in base /tmp'
install -m 0644 -- "$package" "$root/tmp/mmga-upgrade.deb"
bwrap --unshare-user --unshare-pid --unshare-net --die-with-parent --uid 0 --gid 0 \
    --bind "$root" / --dev /dev --proc /proc --clearenv \
    --setenv PATH /usr/sbin:/usr/bin:/sbin:/bin --setenv LC_ALL C \
    --setenv DEBIAN_FRONTEND noninteractive /bin/bash -euc '
        dpkg --force-unsafe-io -i /tmp/mmga-upgrade.deb
        dpkg -V "$1"
        sha256sum -c "$2"
        dpkg-query -W mmga-mesa-wayland mmga-clvk mmga-vaapi
    ' repack "$name" "$runtime_sha" | tee "$out/package-verification.log"
cmp -s "$stage/previous-paths" "$package_list" ||
    die "$name package layout changed. Rebuild the rootfs from its source inputs."
if [[ $name == mmga-vaapi ]]; then
    [[ $(readlink "$root$vaapi_link") == libgallium_drv_video.so ]] ||
        die 'unexpected upgraded VA module symlink'
fi

while IFS= read -r path; do
    [[ $path == /* && $path != */../* && $path != */.. ]] ||
        die "unexpected package path: $path"
    if [[ -L $root$path ]]; then
        # Retain the archive member when the packaged VA symlink is unchanged.
        [[ $name == mmga-vaapi && $path == "$vaapi_link" ]] ||
            die "unexpected $name package symlink: $path"
        continue
    fi
    [[ ! -f $root$path ]] || printf '.%s\n' "$path"
done <"$package_list" >"$stage/package-files"
{
    cat "$stage/package-files"
    printf './var/lib/dpkg/%s\n' status status-old
    printf "./var/lib/dpkg/info/$name.%s\n" "${info_files[@]}"
} | LC_ALL=C sort -u >"$out/replaced-files.txt"

tar -tf "$archive" | LC_ALL=C sort >"$stage/base-members"
while IFS= read -r file; do
    [[ -f $root/$file && ! -L $root/$file ]] || die "missing regular file: $file"
done <"$out/replaced-files.txt"
comm -23 "$out/replaced-files.txt" "$stage/base-members" >"$stage/missing-members"
[[ ! -s $stage/missing-members ]] || die 'base is missing an expected replacement member'
tar --delete -f "$archive" -T "$out/replaced-files.txt"
tar --append --no-recursion --format=pax --numeric-owner --owner=0 --group=0 \
    -f "$archive" -C "$root" -T "$out/replaced-files.txt"
tar -tf "$archive" | LC_ALL=C sort >"$stage/final-members"
cmp -s "$stage/base-members" "$stage/final-members" || die 'archive member list changed'

artifact=$out/${archive##*/}.zst
zstd -q -T2 "$archive" -o "$stage/${artifact##*/}"
zstd -tq "$stage/${artifact##*/}"
{
    sha256sum "$base" "$package"
    printf '%s %s -> %s\n' "$name" "$old_version" "$version"
} >"$out/build-inputs.txt"
mv -- "$stage/${artifact##*/}" "$artifact"
(cd -- "$out" && sha256sum "${artifact##*/}" >"${artifact##*/}.sha256")
printf '%s\n' "$artifact"
