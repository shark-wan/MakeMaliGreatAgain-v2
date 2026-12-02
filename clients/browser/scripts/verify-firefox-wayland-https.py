#!/usr/bin/env python3
"""Verify a real HTTPS page in a visible Firefox Wayland window."""
from __future__ import annotations

import argparse
from importlib import import_module
import json
import os
from pathlib import Path
import pwd
import re
import socket
import stat
import subprocess
import tempfile
import time
from urllib.parse import urlsplit


avc = import_module("run-browser-avc")
rdd = import_module("run-firefox-rdd")

PAGE_STATE = """return (() => ({
  origin: location.origin,
  secure: window.isSecureContext,
  complete: document.readyState === 'complete',
  visible: document.visibilityState === 'visible',
  rendered_text: [...document.querySelectorAll('body :is(h1,h2,p,main)')].some(element =>
    element.getClientRects().length && element.innerText.trim().length),
}))();"""


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("url")
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    url = urlsplit(args.url)
    if url.scheme != "https" or not url.hostname or url.username or url.password:
        parser.error("expected an HTTPS URL without credentials")
    desktop_uid = pwd.getpwnam("mmga").pw_uid
    if not desktop_uid or os.getuid() != desktop_uid:
        parser.error("expected the non-root mmga desktop account")
    if any(path.name.startswith("video") for path in Path("/dev").rglob("*")):
        parser.error("expected an isolated /dev without V4L2 devices")
    runtime = Path(os.environ["XDG_RUNTIME_DIR"])
    display = runtime / os.environ["WAYLAND_DISPLAY"]
    if not stat.S_ISSOCK(display.stat().st_mode):
        parser.error("expected a running Wayland session")

    with socket.socket() as picker:
        picker.bind(("127.0.0.1", 0))
        marionette_port = picker.getsockname()[1]
    settings = rdd.PREFERENCES | {
        "marionette.port": marionette_port,
        "media.hardware-video-decoding.enabled": False,
        "media.hardware-video-decoding.force-enabled": False,
        "network.proxy.type": 0,
        "network.trr.mode": 5,
    }
    result = {"uid": os.getuid(), "wayland": True, "https": False}
    with tempfile.TemporaryDirectory(prefix="https-profile.", dir=args.output.parent) as directory:
        profile = Path(directory)
        (profile / "user.js").write_text("".join(
            f"user_pref({json.dumps(key)}, {json.dumps(value)});\n"
            for key, value in settings.items()
        ))
        command = [str(args.binary), "--marionette", "--new-instance", "--profile", directory,
                   "--width=1120", "--height=810", "about:blank"]
        env = os.environ | {"MOZ_ENABLE_WAYLAND": "1", "GDK_BACKEND": "wayland", "WAYLAND_DEBUG": "1"}
        with (profile / "wayland.log").open("w+") as trace:
            with subprocess.Popen(command, env=env, stdout=subprocess.DEVNULL, stderr=trace) as process:
                try:
                    avc.wait_port(marionette_port, 14)
                    with socket.create_connection(("127.0.0.1", marionette_port), timeout=14) as conn:
                        avc.packet_read(conn)
                        rdd.marionette_request(conn, 1, "WebDriver:NewSession", {
                            "capabilities": {"alwaysMatch": {"acceptInsecureCerts": False}},
                        })
                        rdd.marionette_request(conn, 2, "WebDriver:Navigate", {"url": args.url})
                        state = rdd.marionette_request(conn, 3, "WebDriver:ExecuteScript", {
                            "script": PAGE_STATE, "args": [],
                        })["value"]
                        final_origin = urlsplit(state["origin"])
                        page_checks = ("secure", "complete", "visible", "rendered_text")
                        result.update({name: bool(state[name]) for name in page_checks})
                        result["same_https_origin"] = (
                            final_origin.scheme == "https" and final_origin.hostname == url.hostname
                            and (final_origin.port or 443) == (url.port or 443)
                        )
                        result["https"] = all(result[name] for name in (*page_checks, "same_https_origin"))
                        time.sleep(0.25)
                        rdd.marionette_request(conn, 4, "Marionette:Quit", {})
                        process.wait(timeout=6)
                except (OSError, RuntimeError, KeyError, ValueError, subprocess.TimeoutExpired) as error:
                    result["error"] = type(error).__name__
                finally:
                    if process.poll() is None:
                        process.terminate()
                        try:
                            process.wait(timeout=3)
                        except subprocess.TimeoutExpired:
                            process.kill()
                            process.wait()
                    result["exit"] = process.returncode
            trace.seek(0)
            result["wayland_surface_commits"] = sum(
                re.search(r"wl_surface[@#]\d+\.commit\(", line) is not None for line in trace
            )
    args.output.write_text(json.dumps(result, indent=2) + "\n")
    if "error" in result or not result["https"] or not result["wayland_surface_commits"]:
        return 1
    return 0 if result["exit"] == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
