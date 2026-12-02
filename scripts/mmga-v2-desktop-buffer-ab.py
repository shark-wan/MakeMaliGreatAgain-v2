#!/usr/bin/env python3
"""Run inside the Ubuntu guest through mmga-v2-desktop-buffer-ab.sh."""

import fcntl
import os
from pathlib import Path
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile


SERVICE = "mmga-droidspaces-desktop.service"
CONFIG = Path("/etc/mmga/desktop.env")
GRAPHICS = CONFIG.with_name("graphics.env")
SNAPSHOT = CONFIG.with_name(".desktop-buffer-ab")
ORIGINAL = SNAPSHOT / "original"
OPTION = b"PANVK_KBASE_DRI3"


def run(*argv, **kwargs):
    return subprocess.run(argv, check=True, timeout=35, **kwargs)


def protected(path, *, directory=False, allow_root_group_write=False):
    info = path.lstat()
    valid_type = stat.S_ISDIR if directory else stat.S_ISREG
    forbidden_write = 0o002 if allow_root_group_write and info.st_gid == 0 else 0o022
    if not valid_type(info.st_mode) or info.st_uid != 0 or info.st_mode & forbidden_write:
        raise RuntimeError(f"Expected a protected root-owned path: {path}")
    return info


def contents(path, *, allow_root_group_write=False):
    if path.exists() or path.is_symlink():
        protected(path, allow_root_group_write=allow_root_group_write)
        return path.read_bytes()
    return None


def override(previous, mode):
    prefix = b"\n\n" if previous else b""
    return (previous or b"") + prefix + OPTION + b"=" + mode + b"\n"


def copy_config(source, destination):
    info = protected(source)
    shutil.copy2(source, destination)
    os.chown(destination, info.st_uid, info.st_gid)


def replace_config(previous, mode=None):
    if mode is None and previous is None:
        CONFIG.unlink(missing_ok=True)
        return
    with tempfile.TemporaryDirectory(prefix=".desktop-env-", dir=CONFIG.parent) as work:
        candidate = Path(work) / CONFIG.name
        if previous is not None:
            copy_config(ORIGINAL, candidate)
        if mode is not None:
            if previous is None:
                candidate.touch(mode=0o644)
            candidate.write_bytes(override(previous, mode))
        candidate.replace(CONFIG)


def restart():
    run("systemctl", "restart", SERVICE)
    run("systemctl", "is-active", "--quiet", SERVICE)


def edit(action, mode):
    current = contents(CONFIG)
    if SNAPSHOT.exists() or SNAPSHOT.is_symlink():
        protected(SNAPSHOT, directory=True)
        previous = contents(ORIGINAL)
        if current not in (previous, override(previous, b"0"), override(previous, b"1")):
            raise RuntimeError(f"{CONFIG} changed while the A/B test was active. Saved copy: {SNAPSHOT}")
    elif action == "restore":
        print("No desktop buffer override to restore.")
        return
    else:
        previous = current
        work = Path(tempfile.mkdtemp(prefix=".desktop-buffer-ab-", dir=CONFIG.parent))
        try:
            if previous is not None:
                copy_config(CONFIG, work / ORIGINAL.name)
            work.rename(SNAPSHOT)
        finally:
            if work.exists():
                shutil.rmtree(work)

    if action == "restore":
        replace_config(previous)
        restart()
        shutil.rmtree(SNAPSHOT)
        print("Restored the previous desktop environment and restarted Plasma.")
        return

    replace_config(previous, mode)
    try:
        restart()
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
        replace_config(previous)
        restart()
        shutil.rmtree(SNAPSHOT)
        raise
    print(f"Applied {OPTION.decode()}={mode.decode()}. Open Dolphin and Google Chrome from the Plasma menu.")


def parse_environment(data):
    return dict(entry.split(b"=", 1) for entry in data.split(b"\0") if b"=" in entry)


def cgroup(pid):
    return next(line[3:] for line in (pid / "cgroup").read_bytes().splitlines() if line.startswith(b"0::"))


def chrome_process_role(executable, command_line):
    argv0, _, remaining = command_line.partition(b"\0")
    if not argv0:
        return None
    title_prefix = os.fsencode(executable) + b" "
    if argv0.startswith(title_prefix):
        # Chromium's Linux process title folds the arguments into argv[0].
        arguments = argv0[len(title_prefix):].split()
    else:
        arguments = remaining.split(b"\0")
    for argument in arguments:
        if argument == b"--":
            break
        if argument == b"--type=gpu-process":
            return "chrome-gpu"
        if argument.startswith(b"--type="):
            return None
    return "chrome"


def desktop_processes(uid):
    main_pid = int(run("systemctl", "show", "-p", "MainPID", "--value", SERVICE, stdout=subprocess.PIPE).stdout)
    if main_pid <= 1:
        raise RuntimeError("The desktop service has no main process.")
    group = cgroup(Path(f"/proc/{main_pid}"))
    if not group or group == b"/":
        raise RuntimeError("The desktop service does not have a dedicated cgroup.")
    for pid in Path("/proc").iterdir():
        if not pid.name.isdigit():
            continue
        try:
            scope = cgroup(pid)
            if scope != group and not scope.startswith(group + b"/"):
                continue
            actual_uid = next(line.split()[1] for line in (pid / "status").read_bytes().splitlines() if line.startswith(b"Uid:"))
            if int(actual_uid) != uid:
                continue
            executable = os.readlink(pid / "exe")
            program = Path(executable).name
            if program not in {"kwin_wayland", "plasmashell", "Xwayland", "dolphin", "chrome"}:
                continue
            if program == "chrome":
                program = chrome_process_role(executable, (pid / "cmdline").read_bytes())
                if program is None:
                    continue
            environment = parse_environment((pid / "environ").read_bytes())
        except (FileNotFoundError, ProcessLookupError, StopIteration):
            continue
        yield program, pid.name, environment


def verify(mode, probe, *, released_default=False):
    if released_default:
        if SNAPSHOT.exists() or SNAPSHOT.is_symlink():
            raise RuntimeError("The desktop buffer A/B test still has an active snapshot.")
        for config in (CONFIG, GRAPHICS):
            # The packaged graphics.env is root:root 0664.
            data = contents(config, allow_root_group_write=config == GRAPHICS)
            if re.search(rb"^[ \t]*(?:export[ \t]+)?" + OPTION + rb"[ \t]*=", data or b"", re.M):
                raise RuntimeError(f"{config} overrides the release transport.")
        service_env = shlex.split(run("systemctl", "show", "-p", "Environment", "--value", SERVICE,
                                      stdout=subprocess.PIPE, text=True).stdout)
        if any(entry.startswith(OPTION.decode() + "=") for entry in service_env):
            raise RuntimeError(f"{SERVICE} overrides the release transport.")
        print("DESKTOP_TRANSPORT_SOURCE=OPD2407_RELEASE_DEFAULT", flush=True)
    elif not SNAPSHOT.is_dir() or contents(CONFIG) != override(contents(ORIGINAL), mode):
        raise RuntimeError("The requested test mode has not been applied.")
    uid = int(run("id", "-u", "MMGA", stdout=subprocess.PIPE).stdout)
    processes = {}
    for program, pid, environment in desktop_processes(uid):
        value = environment.get(OPTION, b"<unset>")
        print(f"{program}\tpid={pid}\t{OPTION.decode()}={os.fsdecode(value)}", flush=True)
        if program in {"chrome", "chrome-gpu"}:
            key = "desktop_default_inherited" if released_default else "desktop_override_inherited"
            print(f"{program}\tpid={pid}\t{key}={'yes' if value == mode else 'no'}", flush=True)
            processes[program] = (pid, environment)
            continue
        if value != mode:
            raise RuntimeError(f"{program} did not inherit {OPTION.decode()}={os.fsdecode(mode)}.")
        processes[program] = (pid, environment)
    missing = {"kwin_wayland", "plasmashell", "Xwayland", "dolphin"} - processes.keys()
    if missing:
        raise RuntimeError("Missing processes in the Plasma service: " + ", ".join(sorted(missing)))
    for program in ("chrome", "chrome-gpu"):
        if program not in processes:
            print(f"{program}\tprocess=unavailable", flush=True)
    pid, environment = processes["plasmashell"]
    if not environment.get(b"DISPLAY") or not environment.get(b"XAUTHORITY"):
        raise RuntimeError("Plasma has no authenticated Xwayland display.")
    allowed = (
        OPTION, b"HOME", b"DISPLAY", b"XAUTHORITY", b"XDG_RUNTIME_DIR", b"WAYLAND_DISPLAY",
        b"VK_DRIVER_FILES", b"VK_LOADER_LAYERS_DISABLE", b"__EGL_VENDOR_LIBRARY_FILENAMES",
        b"LIBGL_DRIVERS_PATH", b"MESA_LOADER_DRIVER_DIR", b"MESA_LOADER_DRIVER_OVERRIDE",
        b"GALLIUM_DRIVER", b"GBM_BACKEND", b"GBM_BACKENDS_PATH", b"MMGA_EGL_WAYLAND_KOPPER",
        b"ANLAND_DRM_DEVICE", b"XWAYLAND_GBM_DEVICE",
    )
    probe_env = {key: environment[key] for key in allowed if key in environment}
    probe_env[b"PATH"] = b"/usr/sbin:/usr/bin:/sbin:/bin"
    run("nsenter", "--target", pid, "--mount", "--", "/usr/bin/setpriv", "--reuid=MMGA",
        "--regid=MMGA", "--init-groups", "--", "/usr/bin/python3", "-c", probe, env=probe_env)
    if released_default:
        print("DESKTOP_TRANSPORT_DEFAULT=PASS", flush=True)


def main(probe):
    action, _, selection = sys.argv[1].partition("-")
    mode = {"shm": b"0", "dmabuf": b"1", "default": b"1", "": None}[selection]
    protected(CONFIG.parent, directory=True)
    directory = os.open(CONFIG.parent, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(directory, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if action == "verify":
            verify(mode, probe, released_default=selection == "default")
        else:
            edit(action, mode)
    finally:
        os.close(directory)
