# Anland Rootfs ext4 Image Preflight (2026-11-26)

## Result

Created a sparse ext4 image from the launcher-aware candidate draft. This was a
host-side packaging and metadata preflight only: no ADB, Android device access,
container start, installation, or boot test was performed.

| Item | Value |
| --- | --- |
| Source | `/root/MakeMaliGreatAgain/build/rootfs/anland-kwin-diag-launcher-20261126/draft` |
| Image | `/root/MakeMaliGreatAgain/build/rootfs/anland-kwin-diag-launcher-20261126/mmga-rootfs.ext4` |
| Filesystem | ext4, 4 KiB blocks, journal enabled |
| Filesystem UUID | `36a6c994-b31c-40db-adb3-17119f904abf` |
| Volume label | `MMGA_ROOTFS_PREF` (ext4 label length limit truncated the requested label) |
| Logical image size | 3,221,225,472 bytes (3 GiB) |
| Allocated host storage | 1,933,624 KiB (`stat` reported 3,867,248 512-byte blocks; `du` rounded to 1.9 GiB) |
| SHA-256 | `c679483360d99f494ff636ec83454da8b52d0ebbb338e5ee5418899ecd54de02` |
| e2fsck | `e2fsck -fn` completed all five passes without reported errors; exit status 0 |

The image is an external build artifact and is not tracked in Git. Its only
mountpoint, `/mnt/mmga-rootfs-ext4-image-preflight-20261126`, was unmounted after
verification. The image was left at the exact requested output path.

## Host Preparation and Creation

Initially missing host utilities were `mkfs.ext4`, `e2fsck`, `getfattr`, and
`getfacl`. Installed Debian packages `e2fsprogs`, `attr`, and `acl` to provide
them. `mount`, `rsync`, `getcap`, `losetup`, `dumpe2fs`, and `sha256sum` were
already available. No repository or candidate source files were changed by
image creation.

The output image and mountpoint did not exist before this run. The image was
created and populated with:

```sh
truncate -s 3G /root/MakeMaliGreatAgain/build/rootfs/anland-kwin-diag-launcher-20261126/mmga-rootfs.ext4
mkfs.ext4 -F -L MMGA_ROOTFS_PREFLIGHT /root/MakeMaliGreatAgain/build/rootfs/anland-kwin-diag-launcher-20261126/mmga-rootfs.ext4
mkdir /mnt/mmga-rootfs-ext4-image-preflight-20261126
mount -o loop /root/MakeMaliGreatAgain/build/rootfs/anland-kwin-diag-launcher-20261126/mmga-rootfs.ext4 /mnt/mmga-rootfs-ext4-image-preflight-20261126
rsync -aHAX --numeric-ids --info=stats2 \
  /root/MakeMaliGreatAgain/build/rootfs/anland-kwin-diag-launcher-20261126/draft/ \
  /mnt/mmga-rootfs-ext4-image-preflight-20261126/
```

Rsync reported 89,215 entries: 55,850 regular files, 4,565 directories,
28,792 symlinks, and 8 device nodes. Total regular-file size was 1,718,131,362
bytes. The copy completed without errors.

## Verification

The image was remounted read-only before content and metadata checks. Sampled
SHA-256 values matched for `/etc/passwd`, `/etc/shadow`, `/usr/bin/su`,
`/usr/bin/sudo`, `/usr/bin/kwin_wayland`, and
`/usr/lib/aarch64-linux-gnu/gstreamer1.0/gstreamer-1.0/gst-ptp-helper`.
Sample modes and numeric ownership matched, including setuid bits on `su` and
`sudo`, and the shadow group on `/etc/shadow`.

The source and image had exact matching xattr totals and values across all
89,215 source entries:

| Xattr | Count in source and image |
| --- | ---: |
| `security.selinux` | 93,779 |
| `security.capability` | 2 |
| `system.posix_acl_access` | 2 |
| `system.posix_acl_default` | 2 |

The two file capabilities were retained: `cap_sys_nice=ep` on
`/usr/bin/kwin_wayland`, and `cap_net_bind_service,cap_net_admin,cap_sys_nice=ep`
on the GStreamer `gst-ptp-helper`. The access and default POSIX ACLs on
`/var/log/journal` also matched. `getfattr`, `getcap`, and `getfacl` were used
to inspect these representative entries.

An exact source/image walk compared entry type and mode, numeric UID/GID,
non-directory size, symlink target, and each xattr name/value. The comparison
covered 89,215 entries on each side, found zero metadata or xattr mismatches,
and reported zero scan errors. The host-side `security.selinux` values were
read and compared byte-for-byte; this checks stored xattr values only, not
Android SELinux policy semantics.

A read-only full-tree content/metadata check also reported no differences:

```sh
rsync -naHAXc --numeric-ids --delete --exclude='/lost+found/' \
  --out-format='%i %n%L' SOURCE/ IMAGE_MOUNT/
```

The command exited 0 and emitted zero output lines. The exclusion is only for
`lost+found`, which `mkfs.ext4` creates and which is not present in the source
rootfs. Without the exclusion, dry-run rsync reported only that generated
directory as an extra entry. Directory `st_size` values were excluded from the
exact walk because ext4 directory block allocation differs from the source
filesystem; directory type, mode, UID/GID, symlink target where applicable, and
xattrs were compared.

After unmounting, `e2fsck -fn` exited 0 and reported 89,225 inodes and 492,052
of 786,432 blocks used, with no repair requested or performed. `sha256sum` was
run on the final, unmounted image to record the hash above. `stat` reported
3,867,248 allocated 512-byte blocks (1,933,624 KiB); the image remains sparse
relative to its 3 GiB logical size.

## SELinux and Scope Limitations

The source's sampled `security.selinux` values were
`u:object_r:unlabeled:s0`. The image preserved those values byte-for-byte, but
this proves only host-visible xattr-value preservation. It does **not** prove
that the values have valid or useful semantics under Android's SELinux policy.
Android policy mapping, relabel behavior, mount context, and runtime access
decisions were not tested. Android SELinux host label semantics are therefore
**NOT VERIFIED**. No bulk relabel or synthetic Android labels were applied.

This preflight verifies image construction, host-visible data, metadata, and
ext4 consistency only. It does not prove that Droidspaces can mount or boot the
image, that Android accepts its labels, or that the 3 GiB capacity is adequate
for future rootfs growth. The image had about 981 MiB free immediately after
copy according to the mounted filesystem report. No Android device or ADB
interface was accessed, and no container was started.
