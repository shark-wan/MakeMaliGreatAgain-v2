#!/usr/bin/env python3
"""Verify Wayland HTTPS, AVC playback, or Google Chrome runtime behavior."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import select
import shutil
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlsplit


REMAP_PIPE = """
import os, sys
read_fd, write_fd = map(int, sys.argv[1:3])
os.dup2(read_fd, 3)
os.dup2(write_fd, 4)
for fd in (read_fd, write_fd):
    if fd not in (3, 4):
        os.close(fd)
os.execv(sys.argv[3], sys.argv[3:])
"""

PAGE_STATE = """({
  origin: location.origin,
  secure: isSecureContext,
  complete: document.readyState === 'complete',
  visible: document.visibilityState === 'visible',
  rendered_text: [...document.querySelectorAll('h1,h2,p,main')].some(element =>
    element.getClientRects().length && element.innerText.trim().length),
})"""

AVC_PAGE = """<!doctype html>
<meta charset="utf-8">
<title>Chromium AVC playback</title>
<video muted autoplay playsinline src="avc.mp4"></video>
<script>
const video = document.querySelector('video');
window.presentedFrames = 0;
function countFrame(_, frame) {
  window.presentedFrames = frame.presentedFrames;
  video.requestVideoFrameCallback(countFrame);
}
video.requestVideoFrameCallback(countFrame);
</script>
"""

AVC_STATE = """(() => {
  const video = document.querySelector('video');
  if (!video || typeof window.presentedFrames !== 'number') return null;
  const quality = video.getVideoPlaybackQuality();
  return {
    url: location.href, visible: document.visibilityState === 'visible',
    ended: video.ended, time: video.currentTime, duration: video.duration,
    width: video.videoWidth, height: video.videoHeight,
    frames: quality.totalVideoFrames, dropped: quality.droppedVideoFrames,
    presented: window.presentedFrames, error: video.error?.message ?? null,
  };
})()"""

WEBGL_STATE = """(() => {
  const gl = document.createElement('canvas').getContext('webgl2');
  if (!gl) return {available: false};
  const identity = gl.getExtension('WEBGL_debug_renderer_info');
  const pixel = new Uint8Array(4);
  gl.clearColor(1, 0, 0, 1);
  gl.clear(gl.COLOR_BUFFER_BIT);
  gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixel);
  return {
    available: true, pixel: Array.from(pixel), error: gl.getError(),
    renderer: gl.getParameter(identity ? identity.UNMASKED_RENDERER_WEBGL : gl.RENDERER),
    vendor: gl.getParameter(identity ? identity.UNMASKED_VENDOR_WEBGL : gl.VENDOR),
  };
})()"""

MALI_VAAPI_FLAGS = [
    "--use-gl=angle", "--use-angle=vulkan", "--hardware-video-device-path=/dev/mali0",
    "--enable-features=AcceleratedVideoDecoder,AcceleratedVideoDecodeLinuxGL,VaapiIgnoreDriverChecks",
    "--enable-logging=stderr", "--vmodule=vaapi_wrapper=2,vaapi_video_decoder=2,video_decoder_pipeline=2",
]


class DevToolsPipe:
    def __init__(self, send, receive, deadline):
        self.send = send
        self.receive = receive
        self.deadline = deadline
        self.sequence = 0
        self.pending = b""
        self.media_properties = {}

    def request(self, method, params=None, session=None, reply=True):
        self.sequence += 1
        request = {"id": self.sequence, "method": method, "params": params or {}}
        if session:
            request["sessionId"] = session
        self.send.write(json.dumps(request).encode() + b"\0")
        if not reply:
            return None
        while True:
            line, separator, rest = self.pending.partition(b"\0")
            if separator:
                self.pending = rest
                message = json.loads(line)
                if message.get("method") == "Media.playerPropertiesChanged":
                    event = message["params"]
                    self.media_properties.setdefault(event["playerId"], {}).update(
                        (prop["name"], prop["value"]) for prop in event["properties"]
                    )
                if message.get("id") != self.sequence:
                    continue
                if "error" in message:
                    raise RuntimeError(f"{method}: {message['error']['message']}")
                return message["result"]
            remaining = self.deadline - time.monotonic()
            if remaining <= 0 or not select.select([self.receive], [], [], remaining)[0]:
                raise TimeoutError(f"no response to {method}")
            chunk = self.receive.read(8192)
            if not chunk:
                raise RuntimeError(f"Chromium exited during {method}")
            self.pending += chunk

    def navigate(self, session, url, expression, check):
        navigation = self.request("Page.navigate", {"url": url}, session)
        if navigation.get("errorText"):
            raise RuntimeError(f"navigation failed: {navigation['errorText']}")
        while time.monotonic() < self.deadline:
            result = self.request("Runtime.evaluate", {"expression": expression, "returnByValue": True}, session)
            value = result.get("result", {}).get("value")
            if check(value):
                return value
            time.sleep(0.25)
        raise TimeoutError(f"browser did not show the expected page for {url}")


def request_video_capabilities(pipe, session, result):
    # The GPU WebUI requests decoder capabilities that SystemInfo only reads.
    deadline = pipe.deadline
    pipe.deadline = min(deadline, time.monotonic() + 3)
    try:
        pipe.navigate(
            session, "chrome://gpu/?skip-dawn-info",
            "Boolean(document.querySelector('info-view')?.browserBridge?.gpuInfo)",
            bool,
        )
        wait_until = min(pipe.deadline, time.monotonic() + 2)
        while True:
            gpu = pipe.request("SystemInfo.getInfo")["gpu"]
            result["gpu_info_after_video_capability_request"] = gpu
            remaining = wait_until - time.monotonic()
            if gpu.get("videoDecoding") or remaining <= 0:
                break
            time.sleep(min(0.25, remaining))
    except (RuntimeError, TimeoutError) as error:
        result["video_capability_request_error"] = str(error)
    finally:
        pipe.deadline = deadline


def chromium_process_status(browser_pid):
    """Record kernel sandbox flags for this Chromium instance's children."""
    statuses = {}
    children = {}
    for entry in Path("/proc").iterdir():
        if not entry.name.isdecimal():
            continue
        try:
            lines = (entry / "status").read_text(errors="replace").splitlines()
        except OSError:
            continue
        status = dict(line.split(":\t", 1) for line in lines if ":\t" in line)
        if "PPid" in status:
            pid = int(entry.name)
            statuses[pid] = status
            children.setdefault(int(status["PPid"]), []).append(pid)

    processes = []
    descendants = children.get(browser_pid, [])[:]
    seen = {browser_pid}
    while descendants:
        pid = descendants.pop()
        if pid in seen:
            continue
        seen.add(pid)
        descendants.extend(children.get(pid, []))
        try:
            args = (Path("/proc") / str(pid) / "cmdline").read_bytes().split(b"\0")
        except OSError:
            continue
        for kind in ("gpu-process", "renderer"):
            if f"--type={kind}".encode() in args:
                status = statuses[pid]
                entry = {
                    "pid": pid,
                    "type": kind,
                    "uid": status.get("Uid", "").split(),
                    "no_new_privs": status.get("NoNewPrivs"),
                    "seccomp": status.get("Seccomp"),
                    "seccomp_filters": status.get("Seccomp_filters"),
                }
                if kind == "gpu-process":
                    try:
                        maps = (Path("/proc") / str(pid) / "maps").read_text(errors="replace")
                        entry["driver_mappings"] = sorted({
                            line.split(maxsplit=5)[-1] for line in maps.splitlines()
                            if "libvulkan_panfrost.so" in line or "/mmga-vaapi/" in line
                        })
                    except OSError as error:
                        entry["driver_mappings_error"] = error.strerror
                processes.append(entry)
    return sorted(processes, key=lambda item: item["pid"])


def chrome_process_status(pipe):
    processes = []
    for process in pipe.request("SystemInfo.getProcessInfo")["processInfo"]:
        kind = {"GPU": "gpu-process", "renderer": "renderer"}.get(process["type"])
        if not kind:
            continue
        pid = process["id"]
        proc = Path("/proc") / str(pid)
        item = {"pid": pid, "type": kind}
        try:
            lines = (proc / "status").read_text().splitlines()
            status = dict(line.split(":\t", 1) for line in lines if ":\t" in line)
            item.update(uid=status["Uid"].split(), seccomp=status.get("Seccomp"),
                        no_new_privs=status.get("NoNewPrivs"), seccomp_filters=status.get("Seccomp_filters"))
        except OSError as error:
            item["status_error"] = error.strerror
        if kind == "gpu-process":
            try:
                lines = (proc / "maps").read_text().splitlines()
                item["driver_mappings"] = sorted({
                    line.split(maxsplit=5)[-1] for line in lines
                    if "libvulkan_panfrost.so" in line or "_drv_video.so" in line
                })
            except OSError as error:
                item["driver_mappings_error"] = error.strerror
        processes.append(item)
    return processes


def chrome_runtime_checks(result):
    webgl = result.get("webgl") or {}
    processes = result.get("playback_process_status", result.get("process_status", []))
    gpu = [process for process in processes if process["type"] == "gpu-process"]
    renderers = [process for process in processes if process["type"] == "renderer"]
    mappings = gpu[0].get("driver_mappings", []) if len(gpu) == 1 else []
    return {
        "webgl_pixel": webgl.get("pixel") == [255, 0, 0, 255] and webgl.get("error") == 0,
        "mali_renderer": bool(re.search(r"mali|panvk", webgl.get("renderer") or "", re.I)),
        "renderer_seccomp": bool(renderers) and all(process.get("seccomp") == "2" for process in renderers),
        "gpu_seccomp": len(gpu) == 1 and gpu[0].get("seccomp") == "2",
        "panvk_mapped": any("libvulkan_panfrost.so" in path for path in mappings),
        "mmga_vaapi_mapped": any(
            "/mmga-vaapi/dri/" in path and Path(path).name in (
                "termuxva_drv_video.so", "libgallium_drv_video.so",
            ) for path in mappings
        ),
        "platform_decoder": any(
            player.get("kVideoDecoderName") and player.get("kIsPlatformVideoDecoder") in ("true", True)
            for player in result.get("media", {}).values()
        ),
    }


def probe(args, profile, avc_url, trace, result):
    graphics_flags = []
    if args.mali_vaapi:
        graphics_flags = list(MALI_VAAPI_FLAGS)
        if args.render_node_override:
            graphics_flags.append(f"--render-node-override={args.render_node_override}")
    elif not args.qualify_chrome:
        graphics_flags = ["--disable-gpu"]
    sandbox_flags = ["--gpu-sandbox-start-early"] if args.gpu_sandbox_start_early else []
    playback_flags = ["--autoplay-policy=no-user-gesture-required", "--disable-default-apps"] if avc_url else []
    env = os.environ | {"WAYLAND_DEBUG": "client", "LC_ALL": "C.UTF-8"}
    if args.qualify_chrome:
        env["XDG_DATA_HOME"] = str(Path(profile) / "xdg-data")
    read_request, write_request = os.pipe()
    read_response, write_response = os.pipe()
    with os.fdopen(write_request, "wb", buffering=0) as send, os.fdopen(read_response, "rb", buffering=0) as receive:
        try:
            # The inherited DevTools pipe is private to this disposable profile.
            process = subprocess.Popen(
                [sys.executable, "-c", REMAP_PIPE, str(read_request), str(write_response),
                 str(args.binary), f"--user-data-dir={profile}", "--remote-debugging-pipe",
                 "--no-first-run", "--no-default-browser-check", "--disable-background-networking",
                 "--ozone-platform=wayland", *graphics_flags, *sandbox_flags, *playback_flags,
                 "about:blank"],
                env=env,
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=trace,
                pass_fds=(read_request, write_response),
            )
        finally:
            os.close(read_request)
            os.close(write_response)
        pipe = DevToolsPipe(send, receive, time.monotonic() + 35)
        try:
            result["version"] = pipe.request("Browser.getVersion")["product"]
            targets = pipe.request("Target.getTargets")["targetInfos"]
            page = next(item for item in targets if item["type"] == "page" and item["url"] == "about:blank")
            session = pipe.request("Target.attachToTarget", {"targetId": page["targetId"], "flatten": True})["sessionId"]
            if args.qualify_chrome:
                pipe.request("Media.enable", session=session)
                if args.gpu_sandbox_start_early:
                    result["initial_process_status"] = chrome_process_status(pipe)
                # Sample the same foreground tab before playback starts.
                webgl = pipe.request("Runtime.evaluate", {"expression": WEBGL_STATE, "returnByValue": True}, session)
                result["webgl"] = webgl["result"].get("value")
                result["gpu_info"] = pipe.request("SystemInfo.getInfo")["gpu"]
            if args.url:
                requested = urlsplit(args.url)

                def https_ready(value):
                    if not isinstance(value, dict):
                        return False
                    actual = urlsplit(value["origin"])
                    return (actual.scheme, actual.hostname, actual.port or 443) == (
                        "https", requested.hostname, requested.port or 443
                    ) and all(value[name] for name in ("secure", "complete", "visible", "rendered_text"))

                result["https"] = pipe.navigate(session, args.url, PAGE_STATE, https_ready)

            if avc_url:
                def avc_ended(value):
                    if not isinstance(value, dict) or value["url"] != avc_url:
                        return False
                    result["avc"] = value
                    if value["error"] is not None:
                        raise RuntimeError(f"AVC playback failed: {value['error']}")
                    if args.qualify_chrome and value["presented"] > 0 and "playback_process_status" not in result:
                        result["playback_process_status"] = chrome_process_status(pipe)
                    return (value["visible"] and value["ended"] and value["duration"]
                            and value["time"] >= value["duration"] - 0.05
                            and value["width"] > 0 and value["height"] > 0 and value["presented"] > 0
                            and value["frames"] > value["dropped"])

                pipe.navigate(session, avc_url, AVC_STATE, avc_ended)
            if args.record_process_status:
                result["process_status"] = chrome_process_status(pipe) if args.qualify_chrome else chromium_process_status(process.pid)
            if args.qualify_chrome:
                request_video_capabilities(pipe, session, result)
            result["sandbox"] = pipe.navigate(
                session, "chrome://sandbox/", "document.querySelector('#evaluation')?.innerText",
                lambda value: isinstance(value, str) and bool(value.strip()),
            )
            pipe.request("Browser.close", reply=False)
            send.close()
            process.wait(timeout=6)
        finally:
            if args.qualify_chrome:
                result["media"] = pipe.media_properties
            if args.record_process_status and "process_status" not in result and process.poll() is None:
                result["process_status"] = chromium_process_status(process.pid)
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
            result["exit"] = process.returncode


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("url", nargs="?", help="HTTPS URL to verify")
    parser.add_argument("output", type=Path)
    parser.add_argument("--binary", type=Path, help="override the browser executable path")
    parser.add_argument("--avc-fixture", type=Path, help="local AVC MP4 to play through to its end")
    parser.add_argument("--qualify-chrome", action="store_true", help="probe installed Google Chrome, WebGL, and AVC")
    parser.add_argument("--expect-frames", type=int, help="require this many total video frames at end of playback")
    parser.add_argument("--mali-vaapi", action="store_true", help="request ANGLE Vulkan and VA-API on /dev/mali0")
    parser.add_argument("--render-node-override", type=Path, metavar="DRM_NODE",
                        help="test Chrome's Ozone GBM graphics device override with --mali-vaapi")
    parser.add_argument("--gpu-sandbox-start-early", action="store_true",
                        help="test Chromium GPU sandbox initialization before ANGLE")
    parser.add_argument("--record-process-status", action="store_true", help="sample live GPU and renderer sandbox flags")
    parser.add_argument("--profile-parent", type=Path, help="put the disposable profile in this directory")
    args = parser.parse_args()
    if args.binary is None:
        args.binary = Path("/usr/bin/google-chrome-stable" if args.qualify_chrome else "/usr/bin/chromium")
    if not (args.url or args.avc_fixture):
        parser.error("provide an HTTPS URL or --avc-fixture")
    if args.qualify_chrome and (args.url or not args.avc_fixture):
        parser.error("--qualify-chrome requires a local AVC fixture")
    if args.qualify_chrome:
        args.record_process_status = True
    if args.expect_frames is not None and (not args.avc_fixture or args.expect_frames < 1):
        parser.error("--expect-frames requires a positive count and --avc-fixture")
    if args.gpu_sandbox_start_early and not args.mali_vaapi:
        parser.error("--gpu-sandbox-start-early requires --mali-vaapi")
    if args.url:
        url = urlsplit(args.url)
        if url.scheme != "https" or not url.hostname or url.username or url.password:
            parser.error("expected an HTTPS URL without credentials")
    if args.avc_fixture and not args.avc_fixture.is_file():
        parser.error("expected an existing AVC MP4 fixture")
    if args.mali_vaapi:
        if not args.avc_fixture or not Path("/dev/mali0").is_char_device():
            parser.error("--mali-vaapi requires an AVC fixture and /dev/mali0")
    if args.render_node_override and (
        not args.mali_vaapi or not args.render_node_override.is_absolute()
        or not args.render_node_override.is_char_device()
        or os.major(args.render_node_override.stat().st_rdev) != 226
    ):
        parser.error("--render-node-override requires --mali-vaapi and an absolute DRM device path")
    if args.mali_vaapi or (args.qualify_chrome and os.uname().machine == "aarch64"):
        if any(entry.name.startswith("video") and (not args.qualify_chrome or entry.is_char_device())
               for entry in Path("/dev").iterdir()):
            parser.error("requires a private /dev without V4L2 video devices")
    if os.getuid() == 0:
        parser.error("run as the non-root desktop account")
    runtime = os.environ.get("XDG_RUNTIME_DIR")
    display = os.environ.get("WAYLAND_DISPLAY")
    if not runtime or not display or not (Path(runtime) / display).is_socket():
        parser.error("expected a running Wayland session")
    if not args.binary.is_absolute() or not os.access(args.binary, os.X_OK):
        parser.error("expected an executable absolute Chromium path")

    result = {"uid": os.getuid()}
    if args.qualify_chrome:
        result.update(
            browser=str(args.binary), architecture=os.uname().machine,
            sandbox_options="early_gpu_initialization" if args.gpu_sandbox_start_early else "default",
        )
    if args.mali_vaapi:
        result["vaapi_device_requested"] = "/dev/mali0"
        result["hardware_decode"] = "requires_separate_mediacodec_evidence"
        result["gpu_sandbox_start_early"] = args.gpu_sandbox_start_early
    if args.render_node_override:
        result["render_node_override"] = str(args.render_node_override)
    elif not args.qualify_chrome:
        result["software_rendering"] = True
    with tempfile.TemporaryDirectory(prefix="mmga-chromium.", dir=args.profile_parent or runtime) as profile:
        with args.output.with_suffix(".wayland.log").open("x+") as trace:
            try:
                avc_url = None
                if args.avc_fixture:
                    page = Path(profile) / "avc.html"
                    page.write_text(AVC_PAGE, encoding="utf-8")
                    fixture_copy = page.with_suffix(".mp4")
                    shutil.copyfile(args.avc_fixture, fixture_copy)
                    if args.qualify_chrome:
                        with fixture_copy.open("rb") as fixture:
                            result["avc_sha256"] = hashlib.file_digest(fixture, "sha256").hexdigest()
                    avc_url = page.resolve().as_uri()
                probe(args, profile, avc_url, trace, result)
            except (OSError, RuntimeError, ValueError, KeyError, StopIteration, subprocess.TimeoutExpired) as error:
                result["error"] = str(error)
            trace.seek(0)
            result["wayland_surface_commits"] = sum(
                re.search(r"wl_surface[@#]\d+\.commit\(", line) is not None for line in trace
            )
    result["pass"] = (
        "error" not in result and (not args.url or "https" in result)
        and (not args.avc_fixture or "avc" in result) and result.get("exit") == 0
        and result.get("sandbox") == "You are adequately sandboxed." and result["wayland_surface_commits"] > 0
    )
    if args.qualify_chrome:
        result["checks"] = chrome_runtime_checks(result)
        result["pass"] = result["pass"] and result["checks"]["webgl_pixel"] and result["checks"]["renderer_seccomp"]
    if args.expect_frames is not None:
        result["expected_avc_frames"] = args.expect_frames
        result["pass"] = result["pass"] and result.get("avc", {}).get("frames") == args.expect_frames
    if args.qualify_chrome and args.mali_vaapi:
        result["base_pass"] = result["pass"]
        result["pass"] = result["pass"] and all(result["checks"].values())
    with args.output.open("x") as output:
        json.dump(result, output, indent=2)
        output.write("\n")
    return 0 if result["pass"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
