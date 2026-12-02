#!/usr/bin/env python3
"""Run isolated non-root Firefox/Chromium AVC playback checks.

The test separates browser playback from hardware decoding. It never uses
--no-sandbox, installs packages, starts an Android service, or changes global
browser configuration.
"""
from __future__ import annotations

import argparse
import http.server
import json
import os
from pathlib import Path
import re
import shutil
import socket
import stat
import subprocess
import threading
import time


FIXTURE_HTML = """<!doctype html>
<meta charset="utf-8">
<video id="fixture" muted playsinline preload="auto" src="/avc.mp4"></video>
<pre id="status">pending</pre>
<script>
const video = document.getElementById('fixture');
const status = document.getElementById('status');
window.__mmga = {ready: false, playing: false, error: null};
video.addEventListener('loadedmetadata', () => { window.__mmga.ready = true; });
video.addEventListener('playing', () => { window.__mmga.playing = true; });
video.addEventListener('error', () => {
  window.__mmga.error = video.error?.code ?? -1;
});
video.play().catch((error) => { window.__mmga.error = String(error); });
setInterval(() => {
  status.textContent = JSON.stringify({
    ...window.__mmga,
    readyState: video.readyState,
    currentTime: video.currentTime,
    duration: video.duration,
    paused: video.paused,
    ended: video.ended,
    videoWidth: video.videoWidth,
    videoHeight: video.videoHeight,
    totalVideoFrames: video.getVideoPlaybackQuality().totalVideoFrames,
  });
}, 250);
</script>
"""


class FixtureHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, fmt: str, *args: object) -> None:
        print("HTTP " + (fmt % args), flush=True)

    def guess_type(self, path: str) -> str:
        if path.endswith(".mp4"):
            return "video/mp4"
        return super().guess_type(path)


def packet_read(conn: socket.socket) -> object:
    """Read one length-prefixed Marionette packet."""
    header = b""
    while not header.endswith(b":"):
        chunk = conn.recv(1)
        if not chunk:
            raise RuntimeError("Marionette closed before response")
        header += chunk
    size = int(header[:-1])
    body = b""
    while len(body) < size:
        chunk = conn.recv(size - len(body))
        if not chunk:
            raise RuntimeError("Marionette closed a response")
        body += chunk
    return json.loads(body.decode())


def packet_send(conn: socket.socket, packet: object) -> None:
    """Send one length-prefixed Marionette packet."""
    body = json.dumps(packet, separators=(",", ":")).encode()
    conn.sendall(str(len(body)).encode() + b":" + body)


def wait_port(port: int, timeout: float) -> None:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                return
        except OSError:
            time.sleep(0.1)
    raise RuntimeError(f"port {port} did not open")


def make_user_directory(path: Path) -> None:
    path.mkdir(mode=0o700)
    os.chown(path, 65534, 65534)


def firefox_rdd_sandbox(output: Path) -> list[dict[str, object]]:
    """Capture sandbox flags for this Firefox instance's live RDD process."""
    pids = set()
    for log in output.glob("firefox-media.log.child-*.moz_log"):
        pids.update(re.findall(r"\[RDD (\d+):", log.read_text(errors="replace")))
    found = []
    for pid in sorted(pids, key=int):
        try:
            entry = Path(f"/proc/{pid}")
            status = dict(
                line.split(":\t", 1) for line in (entry / "status").read_text().splitlines()
                if ":\t" in line
            )
        except FileNotFoundError:
            continue
        found.append({
            "pid": int(pid),
            "name": status.get("Name"),
            "uid": status.get("Uid", "").split(),
            "no_new_privs": status.get("NoNewPrivs"),
            "seccomp": status.get("Seccomp"),
            "seccomp_filters": status.get("Seccomp_filters"),
        })
    return found


def run_firefox(
    binary: str,
    output: Path,
    wayland_socket: Path | None,
    force_gl: bool,
) -> dict[str, object]:
    """Exercise the Firefox software playback control through Marionette."""
    profile = output / "firefox-profile"
    runtime = output / "firefox-runtime"
    config = output / "firefox-config"
    make_user_directory(profile)
    make_user_directory(runtime)
    make_user_directory(config)
    (profile / "user.js").write_text(
        'user_pref("browser.shell.checkDefaultBrowser", false);\n'
        'user_pref("browser.startup.page", 0);\n'
        'user_pref("datareporting.healthreport.uploadEnabled", false);\n'
        'user_pref("datareporting.policy.dataSubmissionEnabled", false);\n'
        'user_pref("media.autoplay.default", 0);\n'
        'user_pref("media.autoplay.blocking_policy", 0);\n'
        'user_pref("media.hardware-video-decoding.enabled", false);\n'
        'user_pref("media.hardware-video-decoding.force-enabled", false);\n'
        'user_pref("media.hardware-video-decoding-vulkan.enabled", false);\n'
        'user_pref("toolkit.telemetry.enabled", false);\n'
        + ('user_pref("gfx.webrender.all", true);\n' if force_gl else "")
    )
    os.chown(profile / "user.js", 65534, 65534)

    stderr_path = output / "firefox.stderr.log"
    stdout_path = output / "firefox.stdout.log"
    media_log = output / "firefox-media.log"
    env = os.environ.copy()
    env.update(
        {
            "HOME": str(output),
            "XDG_RUNTIME_DIR": str(runtime),
            "XDG_CONFIG_HOME": str(config),
            "TMPDIR": str(output),
            "MOZ_ENABLE_WAYLAND": "1" if wayland_socket else "0",
            "MOZ_LOG": (
                "sync,timestamp,PlatformDecoderModule:5,MediaDecoder:4,"
                "MediaDecoderStateMachine:4,FFmpegVideo:5,Dmabuf:5"
            ),
            "MOZ_LOG_FILE": str(media_log),
        }
    )

    url = "http://127.0.0.1:18765/index.html"
    command = [
        binary,
        "--marionette",
        "--new-instance",
        "--profile",
        str(profile),
        "about:blank",
    ]
    if wayland_socket:
        env.update({"WAYLAND_DISPLAY": str(wayland_socket), "GDK_BACKEND": "wayland"})
        env.pop("DISPLAY", None)
        env.pop("MOZ_HEADLESS", None)
    else:
        command.insert(1, "--headless")
    if force_gl:
        env.update({"LIBGL_ALWAYS_SOFTWARE": "1", "MESA_LOADER_DRIVER_OVERRIDE": "swrast"})
    result: dict[str, object] = {
        "browser": "firefox",
        "uid": "nobody",
        "sandbox": "default",
        "display": "wayland" if wayland_socket else "headless",
        "force_web_render_gl": force_gl,
        "decode_control": "software_only",
        "hardware_decode": "not_proven",
    }
    conn = None
    with stderr_path.open("w") as stderr, stdout_path.open("w") as stdout:
        process = subprocess.Popen(
            [
                "runuser", "-u", "nobody",
                "--",
                "env",
                *[f"{key}={value}" for key, value in env.items()],
                *command,
            ],
            stdout=stdout,
            stderr=stderr,
        )
    try:
        wait_port(2828, 20)
        conn = socket.create_connection(("127.0.0.1", 2828), timeout=10)
        conn.settimeout(30)
        greeting = packet_read(conn)
        packet_send(
            conn,
            [0, 1, "WebDriver:NewSession", {"capabilities": {"alwaysMatch": {}}}],
        )
        created = packet_read(conn)
        if created[2]:
            raise RuntimeError(f"Marionette NewSession failed: {created[2]}")
        packet_send(conn, [0, 2, "WebDriver:Navigate", {"url": url}])
        navigate = packet_read(conn)
        time.sleep(0.75)
        script = """return (function () {
          const video = document.getElementById('fixture');
          return {
            ready: window.__mmga.ready,
            playing: window.__mmga.playing,
            error: window.__mmga.error,
            readyState: video.readyState,
            currentTime: video.currentTime,
            duration: video.duration,
            paused: video.paused,
            ended: video.ended,
            videoWidth: video.videoWidth,
            videoHeight: video.videoHeight,
          };
        })();"""
        packet_send(
            conn,
            [0, 3, "WebDriver:ExecuteScript", {"script": script, "args": []}],
        )
        state_initial = packet_read(conn)
        time.sleep(1.0)
        packet_send(
            conn,
            [0, 4, "WebDriver:ExecuteScript", {"script": script, "args": []}],
        )
        state_final = packet_read(conn)
        result["sandbox_state"] = firefox_rdd_sandbox(output)
        packet_send(conn, [0, 5, "WebDriver:DeleteSession", {}])
        packet_read(conn)
        result.update(
            {
                "marionette": greeting,
                "navigate": navigate,
                "state_initial": state_initial[3],
                "state_final": state_final[3],
            }
        )
        initial = state_initial[3]["value"]
        final = state_final[3]["value"]
        result["playback"] = bool(
            initial.get("ready")
            and initial.get("playing")
            and initial.get("readyState", 0) >= 3
            and final.get("currentTime", 0) > initial.get("currentTime", 0)
            and not final.get("ended")
            and not final.get("error")
        )
    except Exception as error:
        result["playback"] = False
        result["error"] = repr(error)
    finally:
        if conn:
            conn.close()
        process.terminate()
        try:
            process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
        result["returncode"] = process.returncode

    media_text = ""
    for candidate in output.glob("firefox-media.log*.moz_log"):
        media_text += candidate.read_text(errors="replace")
    result["media_decoder"] = (
        "ffmpeg_video_decoder"
        if "FFmpeg(FFVPX)" in media_text or "ffmpeg video decoder" in media_text
        else "not_observed"
    )
    result["media_hw_accel"] = (
        1 if "Video decode HWAccel=1" in media_text else
        0 if "Video decode HWAccel=0" in media_text else
        None
    )
    result["vaapi_decoded_frames"] = len(re.findall(
        r"\[RDD \d+: [^\n]*\bVA-API frame pts=", media_text
    ))
    if result["vaapi_decoded_frames"] or result["media_hw_accel"] == 1:
        result["playback"] = False
        result["hardware_decode"] = "unexpected_hardware_decode"
        result["error"] = "Firefox software control unexpectedly used hardware decoding"
    elif result["media_hw_accel"] == 0:
        result["hardware_decode"] = "software"
    return result


def chromium_sandbox_state(binary: Path, log_text: str) -> dict[str, object]:
    """Report sandbox activation logs by process and correlate them with VA."""
    helper = binary.parent / "chrome-sandbox"
    setuid_helper = helper.is_file() and (helper.stat().st_mode & 0o4755) == 0o4755
    seccomp_processes = {
        (int(pid), process_type)
        for pid, process_type in re.findall(
            r"^\[(\d+):[^\]\n]+\] Activated seccomp-bpf sandbox for process type: "
            r"([\w-]+)\.",
            log_text, re.MULTILINE,
        )
    }
    seccomp_pids = {pid for pid, _ in seccomp_processes}
    decoder_pids = {
        int(pid) for pid in re.findall(
            r"^\[(\d+):[^\]\n]*vaapi_video_decoder\.cc:\d+\] VaapiVideoDecoder\(\):",
            log_text, re.MULTILINE,
        )
    }
    multithreaded_gpu_pids = {
        int(pid) for pid in re.findall(
            r"^\[(\d+):[^\]\n]+\] InitializeSandbox\(\) called with multiple "
            r"threads in process gpu-process\.",
            log_text, re.MULTILINE,
        )
    }
    state: dict[str, object] = {
        "chrome_sandbox_setuid": setuid_helper,
        "seccomp_activated": "Activated seccomp-bpf sandbox" in log_text,
        "seccomp_activated_process_types": sorted(
            {process_type for _, process_type in seccomp_processes}
        ),
        "gpu_sandbox_multithreaded_pids": sorted(multithreaded_gpu_pids),
        "vaapi_decoder_processes": [
            {"pid": pid, "seccomp_activation_logged": pid in seccomp_pids}
            for pid in sorted(decoder_pids)
        ],
    }
    if not setuid_helper:
        state["note"] = (
            "No setuid chrome-sandbox; Chromium uses its default user-namespace "
            "sandbox path when available."
        )
    return state


def run_chromium(
    binary: str, output: Path, va_device: Path | None, device_group: str | None,
) -> dict[str, object]:
    """Exercise Chromium's local AVC page without --no-sandbox."""
    result: dict[str, object] = {
        "browser": "chromium",
        "uid": "nobody",
        "sandbox": "default",
        "hardware_decode": "not_proven",
    }
    path = Path(binary)
    if not path.is_file() or not os.access(path, os.X_OK):
        result.update(
            {
                "status": "blocked",
                "reason": (
                    "Chromium binary not installed or supplied; no system package "
                    "was installed."
                ),
            }
        )
        return result

    profile = output / "chromium-profile"
    runtime = output / "chromium-runtime"
    config = output / "chromium-config"
    make_user_directory(profile)
    make_user_directory(runtime)
    make_user_directory(config)
    env = os.environ.copy()
    env.update(
        {
            "HOME": str(output),
            "XDG_RUNTIME_DIR": str(runtime),
            "XDG_CONFIG_HOME": str(config),
        }
    )
    private_lib = os.environ.get("CHROMIUM_PRIVATE_LIB")
    if private_lib and Path(private_lib).is_dir():
        env["LD_LIBRARY_PATH"] = private_lib

    command = [
        binary,
        "--headless=new",
        f"--user-data-dir={profile}",
        "--autoplay-policy=no-user-gesture-required",
        "--virtual-time-budget=4000",
        "--dump-dom",
        "--enable-logging=stderr",
        "--v=1",
    ]
    if va_device:
        command += [
            f"--hardware-video-device-path={va_device}",
            "--enable-features=AcceleratedVideoDecoder,VaapiIgnoreDriverChecks",
            "--vmodule=vaapi_wrapper=2,vaapi_video_decoder=2,video_decoder_pipeline=2",
            "--use-gl=angle",
            "--use-angle=swiftshader",
        ]
        result["va_device"] = str(va_device)
    command.append("http://127.0.0.1:18765/index.html")
    runner = ["runuser", "-u", "nobody"]
    if device_group:
        runner += ["-g", "nogroup", "-G", device_group]
    log_path = output / "chromium.stderr.log"
    with log_path.open("w") as stream:
        process = subprocess.run(
            [
                *runner,
                "--",
                "env",
                *[f"{key}={value}" for key, value in env.items()],
                *command,
            ],
            stdout=subprocess.PIPE,
            stderr=stream,
            text=True,
            timeout=40,
        )
    html = process.stdout
    (output / "chromium.stdout.html").write_text(html)
    log_text = log_path.read_text(errors="replace")
    state = None
    if '<pre id="status">' in html:
        state_text = html.split('<pre id="status">', 1)[1].split("</pre>", 1)[0]
        try:
            state = json.loads(state_text)
        except json.JSONDecodeError:
            pass

    render_nodes = sorted(str(path) for path in Path("/dev/dri").glob("renderD*"))
    no_render_node = (
        "failed to find a suitable render node" in log_text
        or "hasn't been called or that method failed to find a suitable render node"
        in log_text
    )
    result.update(
        {
            "status": "ran",
            "returncode": process.returncode,
            "state": state,
            "sandbox_state": chromium_sandbox_state(path, log_text),
            "render_nodes": render_nodes,
            "playback": bool(
                state
                and state.get("ready")
                and state.get("playing")
                and state.get("readyState", 0) >= 3
                and state.get("currentTime", 0) > 0
                and not state.get("error")
            ),
        }
    )
    if no_render_node:
        result["hardware_decode"] = "blocked_no_render_node"
    return result


def generate_fixture(output: Path, source: Path | None) -> None:
    fixture = output / "avc.mp4"
    if source:
        shutil.copyfile(source, fixture)
    else:
        subprocess.run(
            [
                "ffmpeg",
                "-hide_banner",
                "-loglevel",
                "warning",
                "-y",
                "-f",
                "lavfi",
                "-i",
                "testsrc2=size=640x360:rate=30",
                "-frames:v",
                "300",
                "-c:v",
                "libx264",
                "-profile:v",
                "baseline",
                "-pix_fmt",
                "yuv420p",
                "-bf",
                "0",
                "-g",
                "30",
                "-movflags",
                "+faststart",
                str(fixture),
            ],
            check=True,
        )
    (output / "index.html").write_text(FIXTURE_HTML)
    os.chown(fixture, 65534, 65534)
    os.chown(output / "index.html", 65534, 65534)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--fixture", type=Path, help="Use a prepared local AVC MP4")
    parser.add_argument("--firefox-wayland-socket", type=Path)
    parser.add_argument("--firefox-web-render-gl", action="store_true",
                        help="Evaluate Firefox GL WebRender with Mesa software rendering")
    parser.add_argument("--chromium-va-device", type=Path,
                        help="Evaluate Chromium's explicit VA device with SwiftShader rendering")
    parser.add_argument("--chromium-device-group",
                        help="Add one supplemental device group to Chromium's test user")
    parser.add_argument(
        "--firefox-bin",
        help="Opt into the software playback control; requires no /dev/video* entries",
    )
    parser.add_argument(
        "--chromium-bin",
        default=shutil.which("chromium") or shutil.which("chromium-browser"),
    )
    args = parser.parse_args()
    wayland_socket = args.firefox_wayland_socket
    if (wayland_socket or args.firefox_web_render_gl) and not args.firefox_bin:
        parser.error("Firefox display options require --firefox-bin")
    if wayland_socket and (
        not wayland_socket.is_absolute() or not wayland_socket.exists()
        or not stat.S_ISSOCK(wayland_socket.stat().st_mode)
    ):
        parser.error("--firefox-wayland-socket must name an absolute Wayland socket")
    if args.firefox_web_render_gl and not wayland_socket:
        parser.error("--firefox-web-render-gl requires --firefox-wayland-socket")
    va_device = args.chromium_va_device
    if args.firefox_bin or (args.chromium_bin and va_device):
        browser = "Firefox" if args.firefox_bin else "Chromium explicit VA-API"
        # ARM browser builds can include a V4L2 path alongside VA-API.
        try:
            video_entries = sorted(str(path) for path in Path("/dev").iterdir()
                                   if path.name.startswith("video"))
        except OSError as error:
            parser.error(f"cannot verify {browser} video device isolation: {error}")
        if video_entries:
            parser.error(f"{browser} requires a device view without /dev/video*: "
                         + ", ".join(video_entries))
    if va_device and (
        not va_device.is_absolute() or not va_device.exists()
        or not stat.S_ISCHR(va_device.stat().st_mode)
    ):
        parser.error("--chromium-va-device must name an absolute character device")
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    generate_fixture(output, args.fixture)
    os.chown(output, 65534, 65534)
    os.chdir(output)

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 18765), FixtureHandler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        firefox = (
            run_firefox(
                args.firefox_bin, output, wayland_socket,
                args.firefox_web_render_gl,
            )
            if args.firefox_bin
            else {
                "status": "skipped",
                "reason": "Firefox software control requires explicit --firefox-bin",
                "hardware_decode": "not_proven",
            }
        )
        chromium = (
            run_chromium(args.chromium_bin, output, va_device, args.chromium_device_group)
            if args.chromium_bin
            else {
                "status": "blocked",
                "reason": "Chromium not installed; no system package was installed.",
                "hardware_decode": "not_proven",
            }
        )
    finally:
        server.shutdown()
    results = {"firefox": firefox, "chromium": chromium}
    (output / "results.json").write_text(
        json.dumps(results, indent=2, sort_keys=True) + "\n"
    )
    print(json.dumps(results, indent=2, sort_keys=True))
    primary_result = firefox if args.firefox_bin else chromium
    return 0 if primary_result.get("playback") else 1


if __name__ == "__main__":
    raise SystemExit(main())
