#!/usr/bin/env python3
"""Pair stock Android Vulkan with PanVK on one Droidspaces device."""

import argparse
import csv
import hashlib
import json
import os
import posixpath
import re
import shlex
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path, PurePosixPath


PROJECT = Path(__file__).resolve().parents[1]
DROIDSPACES = "/data/local/Droidspaces/bin/droidspaces"
BOOT_ID = "/proc/sys/kernel/random/boot_id"
GPU_FREQUENCY_EVENTS = (
    "power/gpu_frequency",
    "ged/GPU_DVFS__Policy__Frame_based__Frequency",
    "ged/GPU_DVFS__Frequency",
)
FAULT_PATTERN = re.compile(
    r"\bCS_FATAL\b|\bCS_FAULT\b|CSF.*(?:bus fault|unrecoverable|group fault)|"
    r"(?:Mali|kbase|GPU).*(?:page fault|bus fault|reset timed out|"
    r"KCPU.*fence.*timeout)", re.IGNORECASE
)
STATE = r"""
date -u +%Y-%m-%dT%H:%M:%SZ
printf 'boot_id='; cat /proc/sys/kernel/random/boot_id
printf 'loadavg='; cat /proc/loadavg
# Read one sysfs attribute at a time without launching cat or printf per field.
read_attr() {
    if [ -n "${KSH_VERSION:-}${BASH_VERSION:-}" ]; then
        value=$(<"$1") 2>/dev/null
    else
        value=$(cat "$1" 2>/dev/null)
    fi
}
state_row() {
    if [ -n "${KSH_VERSION:-}" ]; then
        print -r -- "$1	$2	$3	$4"
    else
        printf '%s\t%s\t%s\t%s\n' "$@"
    fi
}
for node in /sys/class/thermal/thermal_zone*; do
    read_attr "$node/type" || continue
    type=$value
    read_attr "$node/temp" || continue
    state_row thermal "${node##*/}" "$type" "$value"
done
for node in /sys/class/devfreq/* /sys/class/devfreq-dev/*; do
    for field in name cur_freq min_freq max_freq governor; do
        read_attr "$node/$field" || continue
        state_row devfreq "${node##*/}" "$field" "$value"
    done
done
"""


def command(args, *, check=True, timeout=30):
    result = subprocess.run(
        args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        text=True, errors="replace", timeout=timeout, check=False,
    )
    if check and result.returncode:
        raise ValueError(f"{shlex.join(args)} exited {result.returncode}: {result.stdout.strip()}")
    return result


class Device:
    def __init__(self, serial):
        self.adb = ["adb", "-s", serial]
        self.root_prefix = []
        if command([*self.adb, "get-state"], check=False).returncode:
            if re.fullmatch(r"[^: ]+:[0-9]+", serial):
                command(["adb", "connect", serial])
        command([*self.adb, "get-state"])
        if self.shell("id", "-u") != "0":
            self.root_prefix = ["su", "-c"]
            if self.shell("id", "-u") != "0":
                raise ValueError("ADB root access is required")

    def script(self, script, *, log=None, timeout=30):
        remote = shlex.join([*self.root_prefix, script]) if self.root_prefix else script
        result = command([*self.adb, "shell", remote], check=False, timeout=timeout)
        if log is not None:
            log.write_text(result.stdout)
        if result.returncode:
            detail = f"see {log}" if log else result.stdout.strip()
            raise ValueError(f"ADB command exited {result.returncode}: {detail}")
        return result.stdout.strip()

    def shell(self, *args, **kwargs):
        return self.script(shlex.join(map(str, args)), **kwargs)

    def push(self, source, destination):
        # The staging directory belongs to root even when adbd runs as shell.
        script = f"cat > {shlex.quote(destination)}"
        remote = shlex.join([*self.root_prefix, script]) if self.root_prefix else script
        with source.open("rb") as stream:
            result = subprocess.run([*self.adb, "shell", "-T", remote], stdin=stream,
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    text=True, errors="replace", timeout=30, check=False)
        if result.returncode:
            raise ValueError(f"cannot stage {source.name}: {result.stdout.strip()}")


def fields(line):
    return dict(word.split("=", 1) for word in shlex.split(line) if "=" in word)


def read_trial(log, workload, args, expected_driver, expected_shaders):
    frames = args.frames
    prefix = "PERF-" if workload == "compute" else "PERF-GRAPHICS-"
    lines = log.read_text().splitlines()
    if f"{prefix}PASS" not in lines:
        raise ValueError(f"missing probe success marker in {log}")
    shaders = dict(line.split()[1:] for line in lines if line.startswith("PERF-SHADER "))
    if shaders != expected_shaders:
        raise ValueError(f"unexpected embedded shaders in {log}")
    affinity = fields(next(line for line in lines if line.startswith("PERF-AFFINITY ")))
    if args.cpu is not None and affinity.get("cpu") != str(args.cpu):
        raise ValueError(f"unexpected CPU affinity in {log}")
    identity = fields(next(line for line in lines if line.startswith(f"{prefix}DEVICE ")))
    config = fields(next(line for line in lines if line.startswith(f"{prefix}CONFIG ")))
    if identity.get("driver") != expected_driver or identity.get("vendor") != "0x13b5":
        raise ValueError(f"unexpected Vulkan driver in {log}")
    if config.get("warmup") != str(args.warmup) or config.get("frames") != str(frames):
        raise ValueError(f"unexpected number of configured samples in {log}")
    samples = [line.split(maxsplit=2) for line in lines if line.startswith(f"{prefix}FRAME ")]
    if [int(row[1]) for row in samples] != list(range(frames)):
        raise ValueError(f"incomplete samples in {log}")
    records = [fields(row[2]) for row in samples]

    metrics = ["wall_ns", "submit_ns"]
    if workload == "compute":
        values = fields(next(line for line in lines if line.startswith("PERF-OUTPUT ")))
        if (values.get("verified") != "1" or config.get("timestamps") != args.timestamps
                or config.get("dispatches_per_submit") != str(args.dispatches)):
            raise ValueError(f"invalid compute readback, dispatch count or timestamp mode in {log}")
        fingerprint = [values["hash"]]
        metrics.append("wait_ns")
        if args.timestamps == "compute":
            metrics.append("gpu_ns")
    else:
        if any(row.get("verified") != "1" for row in records):
            raise ValueError(f"invalid graphics readback in {log}")
        fingerprint = [row["hash"] for row in records]
        expected_timestamps = "off" if args.graphics_no_timestamps else "graphics"
        if config.get("timestamps", "graphics") != expected_timestamps:
            raise ValueError(f"unexpected graphics timestamp mode in {log}")
        if not args.graphics_no_timestamps:
            metrics.extend(("render_ns", "copy_ns", "gpu_ns"))
    medians = {metric: statistics.median(int(row[metric]) for row in records) for metric in metrics}
    return identity["device"], fingerprint, medians


def safe_temporary_path(path, parent):
    if not re.fullmatch(re.escape(parent) + r"/mmga-vk-ab\.[A-Za-z0-9]+", path):
        raise ValueError(f"unexpected staging directory: {path}")
    return path


def fingerprint_icd(device, guest_root, manifest):
    if not manifest.startswith("/"):
        raise ValueError(f"ICD manifest must be an absolute guest path: {manifest}")
    descriptor = json.loads(device.shell("cat", f"{guest_root}{manifest}"))
    library = descriptor["ICD"]["library_path"]
    if not library.startswith("/"):
        if "/" not in library:
            raise ValueError(f"{manifest} must declare a filesystem path for library_path")
        library = posixpath.normpath(posixpath.join(posixpath.dirname(manifest), library))
    return library, device.shell("sha256sum", f"{guest_root}{library}").split()[0]


def bundle_hashes(bundle, files):
    hashes = {}
    for name in files:
        with (bundle / name).open("rb") as stream:
            hashes[name] = hashlib.file_digest(stream, "sha256").hexdigest()
    return hashes


def kernel_state(device):
    lines = device.shell("dmesg").splitlines()
    timestamps = [float(match[1]) for line in lines
                  if (match := re.match(r"^(?:<\d+>)?\[\s*([0-9.]+)\]", line))]
    if not timestamps:
        raise ValueError("kernel log must expose monotonic timestamps")
    return max(timestamps), lines


def check_kernel(device, previous_marker, out):
    marker, lines = kernel_state(device)
    if marker < previous_marker:
        raise ValueError("kernel log timestamp went backwards")
    faults = []
    for line in lines:
        timestamp = re.match(r"^(?:<\d+>)?\[\s*([0-9.]+)\]", line)
        if timestamp and float(timestamp[1]) > previous_marker and FAULT_PATTERN.search(line):
            faults.append(line)
    if faults:
        (out / "gpu-faults.log").write_text("\n".join(faults) + "\n")
        raise ValueError(f"new GPU fault during comparison: {out / 'gpu-faults.log'}")
    return marker


def configure_frequency_trace(device, instance, out):
    commands = ["set -e", "printf '0\\n' > tracing_on", "printf 'mono\\n' > trace_clock",
                "printf '256\\n' > buffer_size_kb", "cat trace_clock"]
    for event in GPU_FREQUENCY_EVENTS:
        event_path = f"events/{event}"
        commands.append(f"if test -e {event_path}/enable; then "
                        f"printf '1\\n' > {event_path}/enable; "
                        f"printf '%s\\n' {event}; cat {event_path}/format; fi")
    device.script(f"cd {instance} && {{ {'; '.join(commands)}; }}",
                  log=out / "frequency-events.txt")
    formats = (out / "frequency-events.txt").read_text().splitlines()
    if not formats or "[mono]" not in formats[0] or not any(
            event in formats for event in GPU_FREQUENCY_EVENTS):
        raise ValueError("no GPU frequency event or monotonic trace clock available")


def write_summary(trials, out):
    labels = list(dict.fromkeys(row["label"] for row in trials))
    metrics = sorted(trials[0]["medians_ns"])
    with (out / "paired-ratios.tsv").open("w", newline="") as stream:
        writer = csv.writer(stream, delimiter="\t", lineterminator="\n")
        writer.writerow(["round", "metric", "numerator", "denominator", "ratio"])
        for number in sorted({row["round"] for row in trials}):
            pair = {row["label"]: row["medians_ns"] for row in trials if row["round"] == number}
            for label in labels:
                if label == "stock":
                    continue
                denominators = ["stock"]
                if label == "panvk":
                    denominators.extend(other for other in labels if other not in {"stock", "panvk"})
                for denominator in denominators:
                    for metric in metrics:
                        base = pair[denominator][metric]
                        writer.writerow([number, metric, label, denominator,
                                         f"{pair[label][metric] / base:.6f}" if base else ""])


def run(args, out):
    workload = args.workload
    tool = "compute" if workload == "compute" else "graphics"
    shaders = (
        ["compute_recurrence.spv"] if workload == "compute"
        else ["graphics_pattern.vert.spv", "graphics_pattern.frag.spv"]
    )
    files = [f"{tool}-timing-android", f"{tool}-timing-linux", "mmga-hostpid-exec", *shaders]
    hashes = bundle_hashes(args.bundle, files)
    shader_hashes = {name: hashes[name] for name in shaders}
    device = Device(args.serial)
    target = device.shell(DROIDSPACES, "pid", args.container)
    if not re.fullmatch(r"[1-9][0-9]*", target):
        raise ValueError(f"cannot resolve live Droidspaces PID for {args.container}")
    guest_root = f"/proc/{target}/root"
    boot = device.shell("cat", BOOT_ID)
    mount_namespace = device.shell("readlink", f"/proc/{target}/ns/mnt")
    guest_entry = []
    pid_namespaces = {"host": device.shell("readlink", "/proc/self/ns/pid")}
    if args.compare_guest_user:
        guest_entry = [DROIDSPACES, f"--name={args.container}", f"--user={args.compare_guest_user}", "run", "--"]
        guest_uid = device.shell(*guest_entry, "/usr/bin/id", "-u")
        guest_gid = device.shell(*guest_entry, "/usr/bin/id", "-g")
        if (guest_uid, guest_gid) != (str(args.uid), str(args.gid)):
            raise ValueError(f"guest user has UID/GID {guest_uid}:{guest_gid}; pass matching --uid and --gid")
        groups = ",".join(device.shell(*guest_entry, "/usr/bin/id", "-G").split())
        pid_namespaces["guest"] = device.shell(*guest_entry, "/usr/bin/readlink", "/proc/self/ns/pid")
        if pid_namespaces["host"] == pid_namespaces["guest"]:
            raise ValueError("the direct Droidspaces command shares the host PID namespace")
    else:
        groups = args.groups or device.shell("stat", "-c", "%g", guest_root + "/dev/mali0")
    if not re.fullmatch(r"[0-9]+(?:,[0-9]+)*", groups):
        raise ValueError("invalid guest supplemental groups")
    manifests = {"panvk": args.panvk_icd}
    if args.compare_kraid:
        manifests["kraid-off"] = args.panvk_icd
    if guest_entry:
        manifests["guest-pid"] = args.panvk_icd
    if args.compare_pidns:
        manifests["isolated-pid"] = args.panvk_icd
    if args.control_icd:
        manifests["control"] = args.control_icd
    drivers = {label: fingerprint_icd(device, guest_root, path) for label, path in manifests.items()}
    if args.control_icd and drivers["control"][1] == drivers["panvk"][1]:
        raise ValueError("PanVK and control ICDs select the same binary")
    (out / "identity.json").write_text(json.dumps({
        "boot_id": boot, "mount_namespace": mount_namespace, "pid_namespaces": pid_namespaces,
        "target_pid": target,
        "options": {key: value for key, value in vars(args).items() if key != "serial"},
        "guest_gpu_groups": groups, "probe_sha256": hashes,
        "android_build": device.shell("getprop", "ro.build.fingerprint"),
        "model": device.shell("getprop", "ro.product.model"), "icds": drivers,
        "android_loader": device.shell("sha256sum", "/system/lib64/libvulkan.so"),
        "android_vendor_icds": device.script(
            'for file in /vendor/lib64/hw/vulkan.*.so; do '
            'if [ -f "$file" ]; then sha256sum "$file"; fi; done'
        ).splitlines(),
    }, default=str, indent=2) + "\n")

    def check_target():
        if device.shell("cat", BOOT_ID) != boot:
            raise ValueError("Android boot ID changed")
        if (device.shell(DROIDSPACES, "pid", args.container) != target
                or device.shell("readlink", f"/proc/{target}/ns/mnt") != mount_namespace):
            raise ValueError("Droidspaces target changed")

    android_stage = ""
    guest_stage = ""
    trace_instance = ""
    try:
        android_stage = safe_temporary_path(
            device.shell("mktemp", "-d", "/data/local/tmp/mmga-vk-ab.XXXXXXXX"), "/data/local/tmp"
        )
        guest_stage = safe_temporary_path(
            device.shell("mktemp", "-d", f"{guest_root}/tmp/mmga-vk-ab.XXXXXXXX"),
            f"{guest_root}/tmp",
        )
        for name in files[:3]:
            device.push(args.bundle / name, f"{android_stage}/{name}")
            staged_hash = device.shell("sha256sum", f"{android_stage}/{name}").split()[0]
            if staged_hash != hashes[name]:
                raise ValueError(f"staging checksum mismatch for {name}")
            device.shell("chmod", "755", f"{android_stage}/{name}")
        if args.trace_gpu_frequency:
            instance = f"/sys/kernel/tracing/instances/{posixpath.basename(android_stage)}"
            device.shell("mkdir", instance)
            trace_instance = instance
            configure_frequency_trace(device, trace_instance, out)
        device.shell("cp", f"{android_stage}/{tool}-timing-linux", guest_stage)
        device.shell("chmod", "755", guest_stage, f"{guest_stage}/{tool}-timing-linux")
        guest_path = guest_stage.removeprefix(guest_root)
        launcher = f"{android_stage}/mmga-hostpid-exec"
        entry = [launcher, "--target-pid", target, "--uid", args.uid, "--gid", args.gid,
                 "--groups", groups, "--chdir", guest_path, "--"]
        if args.compare_pidns:
            isolated_entry = [*entry[:-1], "--fork-pidns", "--"]
            for label, launch in (("launcher", entry), ("isolated", isolated_entry)):
                namespace = device.shell(*launch, "/usr/bin/readlink", "/proc/self/ns/pid")
                if not re.fullmatch(r"pid:\[[0-9]+\]", namespace):
                    raise ValueError(f"invalid {label} PID namespace: {namespace}")
                pid_namespaces[label] = namespace
            if (pid_namespaces["launcher"] != pid_namespaces["host"]
                    or pid_namespaces["isolated"] == pid_namespaces["launcher"]):
                raise ValueError("the control did not isolate the PID namespace")
            identity_path = out / "identity.json"
            identity = json.loads(identity_path.read_text())
            identity["pid_namespaces"] = pid_namespaces
            identity_path.write_text(json.dumps(identity, indent=2) + "\n")
        common = ["--warmup", args.warmup, "--frames", args.frames]
        if workload == "compute":
            common += ["--timestamps", args.timestamps, "--dispatches", args.dispatches]
        elif args.graphics_no_timestamps:
            common.append("--no-timestamps")
        if args.cpu is not None:
            affinity = ["taskset", f"{1 << args.cpu:x}"]
        else:
            affinity = []
        commands = {
            "stock": ["/system/bin/env", "-i", "PATH=/system/bin:/vendor/bin", *affinity,
                      f"{android_stage}/{tool}-timing-android", "--expect", "arm", *common]
        }
        for label, path in manifests.items():
            search_path = ":".join([str(PurePosixPath(drivers[label][0]).parent), *args.library_path])
            # The probes measure steady-state work. Keep pipeline disk caches out of each comparison.
            env = ["/usr/bin/env", "-i", "PATH=/usr/bin:/bin", "HOME=/tmp",
                   "VK_LOADER_LAYERS_DISABLE=~implicit~", f"VK_DRIVER_FILES={path}",
                   f"LD_LIBRARY_PATH={search_path}", "MESA_SHADER_CACHE_DISABLE=true"]
            if args.compare_kraid:
                env.append("PAN_USE_KRAID=none" if label == "kraid-off" else "PAN_USE_KRAID=all")
            if args.drirc_config_dir:
                env.append(f"DRIRC_CONFIGDIR={args.drirc_config_dir}")
            launch = entry
            if label == "guest-pid":
                launch = [*guest_entry, "/bin/sh", "-c", 'cd "$1" && shift && exec "$@"', "sh", guest_path]
            if label == "isolated-pid":
                launch = isolated_entry
            commands[label] = [
                *launch, *env, *affinity, f"{guest_path}/{tool}-timing-linux",
                "--expect", "panvk", *common,
            ]

        marker, _ = kernel_state(device)
        labels = list(commands)
        # Reverse the order of every adjacent pair and rotate positions for a third driver.
        trials = []
        first_result = None
        for number in range(1, args.rounds + 1):
            offset = ((number - 1) // 2) % len(labels) if len(labels) == 3 else 0
            order = labels[offset:] + labels[:offset]
            for label in (order if number % 2 else reversed(order)):
                stem = f"{number:02d}-{label}"
                check_target()
                device.script(STATE, log=out / f"{stem}.before")
                print(f"{stem} {workload}", flush=True)
                log = out / f"{stem}.log"
                if trace_instance:
                    device.script(f"cd {trace_instance} && : > trace && printf '1\\n' > tracing_on")
                try:
                    device.shell("timeout", "-k", "2", args.timeout, *commands[label],
                                 log=log, timeout=args.timeout + 10)
                finally:
                    if trace_instance:
                        device.script(f"cd {trace_instance} && printf '0\\n' > tracing_on && cat trace",
                                      log=out / f"{stem}.frequency.trace")
                        device.script(f"cd {trace_instance} && cat per_cpu/cpu*/stats",
                                      log=out / f"{stem}.frequency.stats")
                    check_target()
                    device.script(STATE, log=out / f"{stem}.after")
                    marker = check_kernel(device, marker, out)
                expected = "ARM_PROPRIETARY" if label == "stock" else "MESA_PANVK"
                gpu, readback, medians = read_trial(log, workload, args, expected, shader_hashes)
                if first_result is None:
                    first_result = (gpu, readback)
                elif (gpu, readback) != first_result:
                    raise ValueError(f"device ID or output differs from the first trial: {log}")
                trials.append({"round": number, "label": label, "medians_ns": medians})
                (out / "trial-medians.json").write_text(json.dumps(trials, indent=2) + "\n")
                time.sleep(args.pause)
        for label, path in manifests.items():
            if fingerprint_icd(device, guest_root, path) != drivers[label]:
                raise ValueError(f"{label} ICD changed during measurement")
        write_summary(trials, out)
    finally:
        if trace_instance:
            try:
                device.shell("rmdir", trace_instance)
            except (OSError, ValueError, subprocess.SubprocessError) as error:
                print(f"frequency trace cleanup {trace_instance}: {error}", file=sys.stderr)
        if guest_stage:
            try:
                check_target()
                device.shell("rm", "-rf", guest_stage)
            except (OSError, ValueError, subprocess.SubprocessError) as error:
                print(f"guest cleanup {guest_stage}: {error}", file=sys.stderr)
        if android_stage:
            try:
                device.shell("rm", "-rf", android_stage)
            except (OSError, ValueError, subprocess.SubprocessError) as error:
                print(f"Android cleanup {android_stage}: {error}", file=sys.stderr)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", default="127.0.0.1:5555")
    parser.add_argument("--container", required=True, help="already-running Droidspaces name")
    parser.add_argument("--bundle", type=Path, default=PROJECT / "build/perf")
    parser.add_argument("--build", action="store_true", help="build the probes before measuring")
    parser.add_argument("--panvk-icd", required=True, help="absolute ICD manifest path inside guest")
    controls = parser.add_mutually_exclusive_group()
    controls.add_argument("--control-icd", help="second PanVK ICD inside the same guest")
    controls.add_argument("--compare-kraid", action="store_true", help="compare Kraid all and none using one ICD")
    controls.add_argument("--compare-guest-user", metavar="USER",
                          help="also run the same ICD in the Droidspaces PID namespace as USER")
    controls.add_argument("--compare-pidns", action="store_true",
                          help="compare host and fresh PID namespaces through the same launcher")
    parser.add_argument("--library-path", action="append", default=[], metavar="DIRECTORY",
                        help="append an absolute guest directory to LD_LIBRARY_PATH for PanVK")
    parser.add_argument("--drirc-config-dir", help="absolute guest directory containing Mesa driver defaults")
    parser.add_argument("--uid", type=int, default=9000)
    parser.add_argument("--gid", type=int)
    parser.add_argument("--groups", help="comma-separated GIDs, defaults to guest /dev/mali0 GID")
    parser.add_argument("--cpu", type=int, help="pin both probes and all their threads")
    parser.add_argument("--rounds", type=int, default=4)
    parser.add_argument("--warmup", type=int, default=20)
    parser.add_argument("--frames", type=int, default=30)
    parser.add_argument("--pause", type=float, default=2, help="seconds between trials")
    parser.add_argument("--timeout", type=int, default=40, help="maximum seconds per probe")
    parser.add_argument("--workload", choices=("compute", "graphics"), default="compute")
    parser.add_argument("--trace-gpu-frequency", action="store_true",
                        help="capture Android GPU frequencies in a private monotonic tracefs instance")
    parser.add_argument("--graphics-no-timestamps", action="store_true",
                        help="remove graphics query commands while keeping render, copy and readback")
    parser.add_argument("--dispatches", type=int, default=1, metavar="N",
                        help="compute dispatches per submit (1–64)")
    parser.add_argument("--timestamps", choices=("off", "compute"), default="off",
                        help="compute timestamp mode")
    parser.add_argument("--output", type=Path, help="new directory for raw logs and paired ratios")
    args = parser.parse_args()
    if args.gid is None:
        args.gid = args.uid
    if not (1 <= args.uid < 2**32 - 1 and 1 <= args.gid < 2**32 - 1):
        parser.error("--uid and --gid must be non-root IDs")
    if args.compare_guest_user and (args.groups or not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]*", args.compare_guest_user)):
        parser.error("use --compare-guest-user with a guest account name and without --groups")
    if any(not entry.startswith("/") or ":" in entry for entry in args.library_path):
        parser.error("--library-path requires an absolute guest directory without colons")
    if args.drirc_config_dir and not args.drirc_config_dir.startswith("/"):
        parser.error("--drirc-config-dir requires an absolute guest directory")
    if not 1 <= args.dispatches <= 64 or (args.workload == "graphics" and args.dispatches != 1):
        parser.error("--dispatches accepts 1–64 for the compute workload")
    if args.trace_gpu_frequency and args.workload != "graphics":
        parser.error("--trace-gpu-frequency requires --workload graphics")
    if args.graphics_no_timestamps and args.workload != "graphics":
        parser.error("--graphics-no-timestamps requires --workload graphics")
    if (args.rounds < 2 or args.rounds % 2 or not (1 <= args.frames <= 10000)
            or not (0 <= args.warmup <= 10000) or args.timeout < 1
            or not (0 <= args.pause <= 3600)
            or (args.cpu is not None and not 0 <= args.cpu < 1024)):
        parser.error("use an even round count of at least two and valid frame, timeout, pause and CPU values")
    out = args.output
    if out:
        out.mkdir(parents=True)
    else:
        output_root = PROJECT / "build/perf"
        output_root.mkdir(parents=True, exist_ok=True)
        out = Path(tempfile.mkdtemp(prefix="vulkan-ab-", dir=output_root))
    print(f"Evidence directory: {out}", flush=True)
    try:
        if args.build:
            env = dict(os.environ, MMGA_PERF_HOSTPID="1",
                       MMGA_PERF_OUTPUT_DIR=str(args.bundle.resolve()),
                       MMGA_COMPUTE_WORKLOAD="recurrence", MMGA_COMPUTE_RECURRENCE="affine",
                       MMGA_RECURRENCE_LOCAL_SIZE="4", MMGA_RECURRENCE_UNROLL="1")
            subprocess.run([PROJECT / "scripts/build-compute-perf.sh"], env=env, check=True)
        run(args, out)
    except (OSError, ValueError, KeyError, TypeError, StopIteration, subprocess.SubprocessError) as error:
        print(f"Vulkan A/B failed: {error}", file=sys.stderr)
        return 1
    print(f"Paired ratios: {out / 'paired-ratios.tsv'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
