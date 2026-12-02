# Anland Android Rootfs Staging Preflight (2026-11-26)

## Decision

The Android device has ample `/data/local` capacity, and its Toybox `tar` has
the built-in zstd reader (`-Z`) and numeric-owner extraction (`--numeric-owner`).
However, **the stock Android extraction path cannot be considered a complete
extractor for this archive's xattrs**: Toybox `tar` exposes `--selinux` for
labels but no generic `--xattrs` option. The archive contains SELinux labels,
file capabilities, and POSIX ACL xattrs. Therefore the proposed `adb push` plus
Android `tar` path can restore numeric owners and may restore SELinux labels,
but it does not meet the requirement to preserve all archive xattrs.

The preflight was read-only. No `adb push`, device file creation, extraction,
container `start`/`stop`/`restart`, config edit, or foreground operation was
performed. All Android filesystem and Droidspaces queries used ADB serial
`127.0.0.1:5555`; no `/data/local` path inside the Debian container was used.

## Command Times

Device-local timestamps below are Android time, UTC+08:00. Host timestamps are
UTC. Commands were run on 2026-11-26.

| Time | Scope | Read-only checks |
|---|---|---|
| 18:21:51 +08:00 | Android | `tar`/xattr tool help, `/data/local` filesystem capacity, and current KDE rootfs `du` |
| 18:21:52 +08:00 | Android | Droidspaces help, `show --json`, both project container `info --json` records and configs, socket metadata |
| 10:23:48 UTC | Host | Candidate archive size/hash, zstd frame metadata, tar owner sample, uncompressed stream size, and PAX xattr-name/value counts |

The device shell reported `uid=0(root)` in the initial ADB probe. The exact
device shell commands were invoked as `adb -s 127.0.0.1:5555 shell '<read-only command>'`.

## Archive And Capacity

The candidate is the host artifact
`build/rootfs/anland-kwin-diag-20261126/mmga-rootfs-debian13-arm64.tar.zst`.
It is the KWin diagnostic rootfs candidate documented in
[Anland KWin diagnostic rootfs candidate](anland-kwin-rootfs-candidate-20261126.md),
not the current device KDE rootfs.

| Measurement | Result |
|---|---|
| Compressed archive | 590,611,544 bytes (563 MiB) |
| SHA256 | `cc7716d4029981f03bc6a02eb17905f437118346e01472b0466aec89258c2c4e` |
| Zstandard frames | 1; host `zstd` 1.5.7 reports frame check `XXH64 90c11c38` |
| Decompressed tar stream | 1,865,543,680 bytes |
| Host assembled rootfs directory | 1,843,760 KiB (`build/rootfs/anland-kwin-diag-20261126/draft`) |
| Android `/data/local` filesystem | F2FS; 132,465,152 KiB available at 18:21:51 +08:00 |
| Existing KDE directory rootfs | 1,890,750 KiB at the same query time |

Keeping both the compressed archive and an extracted directory would require
about 2.3 GiB before filesystem overhead, well below the observed available
space. The capacity result is a point-in-time observation; future concurrent
storage use is **NOT VERIFIED**.

The host tar listing confirms numeric ownership is present in the archive; for
example, `./home/mmga` is `62000/62000`. The archive build uses GNU tar with
`--xattrs --xattrs-include='*'` in
[`scripts/build-rootfs.sh`](../scripts/build-rootfs.sh).

PAX metadata inspection found these xattr names in the archive:

| Xattr | Entries observed |
|---|---:|
| `security.selinux` | 89,213; observed value is `u:object_r:unlabeled:s0` |
| `security.capability` | 2 |
| `system.posix_acl_access` | 1 |
| `system.posix_acl_default` | 1 |

This count is from the host archive stream, not from a device extraction.

## Android Tools And Extraction

At 18:21:51 +08:00, the device reported Toybox 0.8.12-android at
`/system/bin/tar`. Its help includes:

- `-Z`: zstd compression/decompression, implemented by `tar` itself.
- `--numeric-owner`: use numeric uid/gid instead of name lookup.
- `--selinux`: save/restore labels.
- No generic `--xattrs` or `--xattrs-include` option.

There is no `zstd` command in the Android shell PATH, and the installed
KernelSU BusyBox 1.36.1.1 has no `zstd`/`unzstd` applet. BusyBox `tar` does
support `--numeric-owner`, but its help has no zstd or xattr option. Android
Toybox `getfattr` and `setfattr` are present; their help exposes per-file
attribute read/set operations, not a tar-compatible recursive metadata
restore. Whether a separately supplied helper could restore binary capability
and ACL values is **NOT VERIFIED**.

The stock-tar extraction syntax supported by the displayed help would be of
this form (not executed):

```sh
tar -xZf /data/local/tmp/<archive>.tar.zst \
  --numeric-owner --selinux \
  -C /data/local/Droidspaces/Containers/<name>/rootfs
```

This covers zstd input and numeric uid/gid restoration. `--selinux` is not a
generic xattr switch, so this command cannot be claimed to preserve the two
`security.capability` attributes and the POSIX ACL attributes. Applying the
archive's Debian `unlabeled` SELinux contexts onto Android F2FS was not tested
and should not be assumed appropriate for host-side labels.

**Conclusion:** the 590 MB transfer and numeric-owner extraction appear
capacity-feasible, but the exact full-preservation requirement is **NO** with
the stock Android tar options observed. Actual `adb push` throughput, checksum
after transfer, Toybox extraction of this exact archive, and post-extraction
metadata are all **NOT VERIFIED** because no device writes were allowed.

## Droidspaces Runtime And Existing Socket

At 18:21:52 +08:00, the installed Android runtime reported Droidspaces v7.2.0
(built Nov 7 2026). Its help shows directory rootfs syntax as `--rootfs=PATH`
and requires `--name=NAME` for a new container. `--rootfs-img=PATH` is the
separate image-rootfs option. The help documents `-C, --conf=PATH`,
`-B, --bind=SRC:DEST[:ro]`, `--gpu`, and `--anland`.

The direct command form for a new directory rootfs container is:

```sh
/data/local/Droidspaces/bin/droidspaces \
  --name=<new-name> \
  --rootfs=/data/local/Droidspaces/Containers/<new-name>/rootfs \
  start
```

Equivalent configuration uses the observed `key=value` format and the
`rootfs_path` key, for example:

```ini
name=<new-name>
hostname=<new-name>
rootfs_path=/data/local/Droidspaces/Containers/<new-name>/rootfs
enable_gpu_mode=1
enable_anland=0
bind_mounts=/data/local/tmp/<unique-socket-dir>:/run/mmga-anland
```

To load an explicit config, the installed help documents
`droidspaces --conf=/path/to/container.config start`. Current device configs
confirm the generated config location under
`/data/local/Droidspaces/Containers/<name>/container.config`. The exact new
container `start`/config-creation behavior was **NOT VERIFIED** because `start`
would mutate device state.

The observed running state was:

| Container | State relevant to staging |
|---|---|
| `mmga-display-live-kde-20261125` | Running; directory rootfs at `/data/local/Droidspaces/Containers/mmga-display-live-kde-20261125/rootfs`; `enable_gpu_mode=1`, `enable_anland=0`; binds `/data/local/tmp/mmga-display-live-20261125-di` to `/run/mmga-anland`; current rootfs is 1,890,750 KiB |
| `mmga-display-live-20261125` | Running; `enable_gpu_mode=1`, `enable_anland=1`; binds the same host directory to `/run/display.sock`; Droidspaces reports Anland socket `/data/local/Droidspaces/Net/anland-d43e51593777b49b0299ec508a3d5f4a.sock` |
| `Debian` | Also running, but not used for any staging-path or `/data/local` observation in this preflight |

The shared host-side display socket is
`/data/local/tmp/mmga-display-live-20261125-di/display.sock` (socket mode
`660`, owner `root:u0_a291`). Both project containers bind its containing
directory, so the existing KDE container and display-daemon container share
this socket path. A new candidate must not reuse it as an independent display
endpoint. A distinct candidate socket/consumer arrangement is **NOT VERIFIED**.

## No-Write Alternative And Limits

No Android-side replacement tool was installed or staged. The no-device-write
alternative is to build and validate an ext4 rootfs image entirely on the host,
preserving numeric IDs, capabilities, ACLs, and other required xattrs during
image population, then defer any transfer or container start until a separately
authorized staging operation. The installed CLI advertises `--rootfs-img=PATH`,
so the image form has a runtime entry point without requiring Android tar to
understand GNU tar PAX xattrs. Image mounting, loop availability for a new
candidate, and successful image-backed launch are **NOT VERIFIED** here.

This alternative was not built or transferred in this preflight. It leaves the
current device unchanged; any later transfer or launch still requires an
explicitly authorized device-write phase. Do not use the Debian container's
`/data/local` as a substitute for the Android path.

## References

- [KWin diagnostic rootfs candidate](anland-kwin-rootfs-candidate-20261126.md)
- [KWin diagnostics deployment preflight](anland-deploy-preflight-20261126.md)
- [Rootfs archive builder](../scripts/build-rootfs.sh)
