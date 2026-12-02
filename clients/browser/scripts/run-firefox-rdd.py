#!/usr/bin/env python3
"""Measure AVC playback in the isolated Firefox RDD session."""
from __future__ import annotations

import argparse
import functools
from http.server import ThreadingHTTPServer
from importlib import import_module
import json
import math
import os
import pwd
from pathlib import Path
import socket
import stat
import subprocess
import threading
import time
from urllib.parse import urlencode

avc = import_module("run-browser-avc")


PAGE_STATE = """return (() => {
  const v = document.querySelector('video');
  const size = [v.videoWidth, v.videoHeight];
  const sample = [];
  if (v.readyState >= 2 && size.every(n => n > 0)) {
    const canvas = document.createElement('canvas');
    canvas.width = 4;
    canvas.height = 4;
    const ctx = canvas.getContext('2d', { willReadFrequently: true });
    ctx.drawImage(v, 0, 0, 4, 4);
    sample.push(...ctx.getImageData(0, 0, 4, 4).data);
  }
  const q = v.getVideoPlaybackQuality();
  return { ...window.__mmga, readyState: v.readyState, time: v.currentTime,
           duration: v.duration, ended: v.ended, size, sample,
           total: q.totalVideoFrames, dropped: q.droppedVideoFrames };
})();"""

PERFORMANCE_HTML = """<!doctype html>
<meta charset="utf-8">
<video muted playsinline preload="auto"></video>
<script>
const video = document.querySelector("video");
const seekTargets = new URLSearchParams(location.search).getAll("seek").map(Number);
const report = window.__mmga = {
  ready: false, playing: false, error: null, frameCallbacks: [],
  playingTimeMs: null, endedTimeMs: null, resizeEvents: [], seeks: [],
};
let activeSeek = null;
let framesBeforeSeek = 4;
video.addEventListener("loadedmetadata", () => { report.ready = true; });
video.addEventListener("playing", () => {
  report.playing = true;
  report.playingTimeMs ??= performance.now();
});
video.addEventListener("ended", () => { report.endedTimeMs = performance.now(); });
video.addEventListener("error", () => { report.error = video.error?.code ?? -1; });
video.addEventListener("resize", () => {
  report.resizeEvents.push({time: video.currentTime, size: [video.videoWidth, video.videoHeight]});
});
video.addEventListener("seeked", () => {
  if (activeSeek) {
    activeSeek.seekedTime = video.currentTime;
  }
});

function onFrame(now, frame) {
  report.frameCallbacks.push({
    callbackMs: now,
    presentationMs: frame.presentationTime,
    expectedDisplayMs: frame.expectedDisplayTime,
    mediaSeconds: frame.mediaTime,
    size: [frame.width, frame.height],
    presentedFrames: frame.presentedFrames,
  });
  if (activeSeek && activeSeek.seekedTime !== null && !video.seeking) {
    activeSeek.firstFrame = frame.mediaTime;
    activeSeek = null;
    framesBeforeSeek = 4;
  } else if (!activeSeek && report.playing &&
             report.seeks.length < seekTargets.length && --framesBeforeSeek === 0) {
    const target = seekTargets[report.seeks.length];
    activeSeek = {target, from: frame.mediaTime, seekedTime: null, firstFrame: null};
    report.seeks.push(activeSeek);
    video.currentTime = target;
  }
  if (!video.ended) {
    video.requestVideoFrameCallback(onFrame);
  }
}

async function playFixture() {
  if (seekTargets.length) {
    // SimpleHTTPRequestHandler does not serve byte ranges. A fully loaded
    // small test fixture remains seekable on the same video element.
    const response = await fetch("/avc.mp4");
    if (!response.ok) {
      throw new Error("fetching AVC fixture failed: " + response.status);
    }
    video.src = URL.createObjectURL(await response.blob());
  } else {
    video.src = "/avc.mp4";
  }
  await video.play();
}

if (typeof video.requestVideoFrameCallback === "function") {
  video.requestVideoFrameCallback(onFrame);
  playFixture().catch(error => { report.error = String(error); });
} else {
  report.error = "requestVideoFrameCallback is unavailable";
}
</script>
"""

PERFORMANCE_STATE = """return (() => {
  const video = document.querySelector("video");
  const {frameCallbacks, ...state} = window.__mmga;
  const quality = video.getVideoPlaybackQuality();
  return {
    ...state, readyState: video.readyState, time: video.currentTime,
    duration: video.duration, ended: video.ended,
    size: [video.videoWidth, video.videoHeight],
    total: quality.totalVideoFrames, dropped: quality.droppedVideoFrames,
    frameCallbackCount: frameCallbacks.length,
  };
})();"""

PREFERENCES = {
    "browser.shell.checkDefaultBrowser": False,
    "browser.startup.page": 0,
    "datareporting.policy.dataSubmissionEnabled": False,
    "gfx.webrender.all": True,
    "media.autoplay.default": 0,
    "media.sanity-test.disabled": True,
    "media.ffmpeg.vaapi.enabled": True,
    "media.hardware-video-decoding.enabled": True,
    "media.hardware-video-decoding.force-enabled": True,
    "media.hardware-video-decoding-vulkan.enabled": False,
    "toolkit.telemetry.enabled": False,
}


def marionette_request(conn: socket.socket, request: int, action: str, args: dict):
    avc.packet_send(conn, [0, request, action, args])
    response = avc.packet_read(conn)
    if response[1] != request or response[2]:
        raise RuntimeError(f"{action} failed: {response}")
    return response[3]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("binary", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--desktop-user", default="mmga",
                        help="run as this non-root desktop user")
    parser.add_argument("--performance", action="store_true")
    parser.add_argument("--stock-apt", action="store_true",
                        help="record upstream FFmpeg/RDD logs without MMGA timing markers")
    parser.add_argument("--default-video-settings", action="store_true",
                        help="exercise the default rendering and decoder preferences")
    parser.add_argument("--fixture", type=Path, default=Path(__file__).with_name("avc.mp4"),
                        help="play this local AVC MP4")
    parser.add_argument("--seek-to", type=float, action="append", default=[],
                        help="seek after four presented frames; repeat for each target in seconds")
    parser.add_argument("--vaapi-timing", action="store_true", help="enable the optional VA-API timing log")
    parser.add_argument("--vaapi-queue-depth", type=int, choices=(1, 2), default=1,
                        help="set the H.264 RDD VA-API export depth in a queue-enabled build")
    args = parser.parse_args()
    if args.vaapi_timing and not args.performance:
        parser.error("--vaapi-timing requires --performance")
    if args.seek_to and not args.performance:
        parser.error("--seek-to requires --performance")
    if any(not math.isfinite(target) or target <= 0 for target in args.seek_to):
        parser.error("seek targets must be finite positive times")
    if not args.fixture.is_file():
        parser.error(f"AVC fixture does not exist: {args.fixture}")
    expected_socket = "/run/mmga-vaapi/termux-va.sock"
    desktop_uid = pwd.getpwnam(args.desktop_user).pw_uid
    if not desktop_uid or os.getuid() != desktop_uid:
        parser.error(f"expected the non-root {args.desktop_user} desktop account")
    if any(entry.name.startswith("video") and entry.is_char_device()
           for entry in Path("/dev").rglob("*")):
        parser.error("unexpected video character device in the isolated /dev")
    if not stat.S_ISCHR(Path("/dev/mali0").stat().st_mode):
        parser.error("isolated /dev/mali0 must be a character device")
    if not args.default_video_settings:
        if os.environ.get("TERMUX_VA_SOCKET") != expected_socket:
            parser.error("the broker requires the exact isolated VA socket path")
        if not stat.S_ISSOCK(Path(expected_socket).stat().st_mode):
            parser.error("the isolated VA control socket is absent")
    results = {
        "sandbox": "default",
        "mode": "performance" if args.performance else "diagnostic",
        "vaapi_queue_depth": args.vaapi_queue_depth,
        "samples": [],
        "sandbox_state": [],
        "uid": os.getuid(),
    }
    profile = args.output / "profile"
    profile.mkdir(mode=0o700)
    page_dir = args.output / "page"
    page_dir.mkdir(mode=0o700)
    (page_dir / "index.html").write_text(PERFORMANCE_HTML if args.performance else avc.FIXTURE_HTML)
    (page_dir / "avc.mp4").symlink_to(args.fixture.resolve())
    server = ThreadingHTTPServer(
        ("127.0.0.1", 0), functools.partial(avc.FixtureHandler, directory=str(page_dir))
    )
    with socket.socket() as picker:
        picker.bind(("127.0.0.1", 0))
        marionette_port = picker.getsockname()[1]
    settings = {**PREFERENCES, "marionette.port": marionette_port}
    if args.default_video_settings:
        settings = {key: value for key, value in settings.items()
                    if not key.startswith(("gfx.", "media.ffmpeg.", "media.hardware-video.",
                                           "media.sanity-test."))}
    (profile / "user.js").write_text("".join(
        f"user_pref({json.dumps(key)}, {json.dumps(value)});\n"
        for key, value in settings.items()
    ))
    env = os.environ | {
        "MOZ_ENABLE_WAYLAND": "1",
        "GDK_BACKEND": "wayland",
        "MMGA_FIREFOX_VAAPI_QUEUE_DEPTH": str(args.vaapi_queue_depth),
        "MOZ_LOG_FILE": str(args.output / "firefox-media.log"),
    }
    if args.performance:
        env["MOZ_LOG"] = "timestamp,FFmpegVideo:4"
        if args.stock_apt:
            env["MOZ_LOG"] = "sync,timestamp,FFmpegVideo:5,PlatformDecoderModule:5"
        elif args.vaapi_timing or args.vaapi_queue_depth == 2:
            # RDD QuickExit can leave buffered log records unwritten.
            env["MOZ_LOG"] += ",sync"
        if args.vaapi_timing:
            env["MOZ_LOG"] += ",MmgaVaapiTiming:3"
    else:
        env.update({
            "MOZ_SANDBOX_LOGGING": "1",
            "MOZ_GL_SPEW": "1",
            "MOZ_LOG": "sync,timestamp,PlatformDecoderModule:5,MediaDecoder:4,FFmpegVideo:5,Dmabuf:5",
        })
    argv = [str(args.binary), "--marionette", "--width=1120", "--height=810",
            "--new-instance", "--profile", str(profile), "about:blank"]
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    process = None
    try:
        with (args.output / "firefox.stdout.log").open("w") as stdout:
            with (args.output / "firefox.stderr.log").open("w") as stderr:
                process = subprocess.Popen(argv, env=env, stdout=stdout, stderr=stderr)
        avc.wait_port(marionette_port, 12)
        with socket.create_connection(("127.0.0.1", marionette_port), timeout=5) as conn:
            results["greeting"] = avc.packet_read(conn)
            marionette_request(conn, 1, "WebDriver:NewSession", {"capabilities": {"alwaysMatch": {}}})
            url = f"http://127.0.0.1:{server.server_port}/index.html"
            if args.seek_to:
                url += "?" + urlencode({"seek": args.seek_to}, doseq=True)
            marionette_request(conn, 2, "WebDriver:Navigate", {"url": url})
            script = PERFORMANCE_STATE if args.performance else PAGE_STATE
            attempt_count = 54 if args.performance else 32
            request = 3
            for _ in range(attempt_count):
                state = marionette_request(conn, request, "WebDriver:ExecuteScript", {
                    "script": script, "args": [],
                })["value"]
                request += 1
                results["samples"].append(state)
                if not results["sandbox_state"] or not args.performance:
                    results["sandbox_state"] = avc.firefox_rdd_sandbox(args.output) or results["sandbox_state"]
                if state["ended"] or state["error"]:
                    break
                time.sleep(0.5)
            if args.performance:
                results["frame_callbacks"] = marionette_request(
                    conn, request, "WebDriver:ExecuteScript", {
                        "script": "return window.__mmga.frameCallbacks;", "args": [],
                    },
                )["value"]
                request += 1
                results["quit"] = marionette_request(conn, request, "Marionette:Quit", {})
                process.wait(timeout=8)
            else:
                marionette_request(conn, request, "WebDriver:DeleteSession", {})
    except (OSError, RuntimeError, KeyError, ValueError, subprocess.TimeoutExpired) as error:
        results["error"] = repr(error)
    finally:
        if process is not None:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
            results["firefox_exit"] = process.returncode
        server.shutdown()
        server.server_close()
    if args.vaapi_queue_depth == 2:
        results["vaapi_queue_depth_active"] = any(
            "MMGA VA-API queue depth 2" in log.read_text(errors="replace")
            for log in args.output.glob("firefox-media.log.child-*.moz_log")
        )
        if not results["vaapi_queue_depth_active"]:
            results.setdefault("error", "Firefox did not enable RDD VA-API queue depth 2")
    (args.output / "results.json").write_text(json.dumps(results, indent=2) + "\n")
    print(json.dumps(results, indent=2))
    if "error" in results or not results["samples"]:
        return 1
    final = results["samples"][-1]
    if final["error"] or not final["ended"]:
        return 1
    if args.performance and (not results["frame_callbacks"] or results["firefox_exit"] != 0):
        return 1
    if args.seek_to and (
        len(final["seeks"]) != len(args.seek_to)
        or any(seek["firstFrame"] is None for seek in final["seeks"])
    ):
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
