# MMGA Anland 5.24 KernelSU module

The module checks the installed Android user 0 APK and extracted ARM64 JNI,
then bind-mounts the matching MMGA JNI read-only. It shares the verified
mount and ColorOS refresh policy with the OPD2407 combined package. The
refresh policy activates only for the qualified ColorOS framework hash.
Use KernelSU Manager to grant Anland root when the manager lacks per-boot
root grants.

On the build host, run the pinned Anland build first and package its output.

```sh
scripts/build-opd2407-anland-jni.sh ANLAND_SOURCE_TAR STOCK_APK build/anland-jni
scripts/build-mmga-v2-anland-module.sh build/anland-jni build/kernel-modules
```

The build checks 25 JNI exports, dynamic dependencies, and 16 KiB ELF load
alignment. The module ZIP embeds the verified library, source manifest and
JNI signatures. Install it through KernelSU Manager on Android. The existing
Anland 5.24 APK must be installed before adding the module.

The combined package retains priority while enabled. For a split OPD2407
installation, stage the Kbase and Anland modules, then disable the combined
package before the activation reboot. For v2 video, stage the independent
MediaCodec module configured for the v2 Droidspaces container. Keep the
combined package installed for rollback. To roll back, re-enable it, disable
the split modules and reboot. The Anland module runtime log is
`/data/adb/modules/mmga_anland_consumer/run/service.log`.

The OPD2407 preflight accepted the stock APK and the packaged JNI and rejected
a modified payload. The service deferred to the enabled combined module.
With that module disabled, the first independent KernelSU boot established the
read-only JNI mount with SELinux Enforcing. The Ubuntu desktop smoke test
is tracked in the development log.

OPD2407 first boot evidence
