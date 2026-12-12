"""Offline regressions for v2. Run with python3 -B tests/test_host.py."""

from pathlib import Path
import runpy
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
TOUCH = runpy.run_path(str(ROOT / "perf/display/input/summarize-touch.py"))


class HostChecks(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name)

    def test_touch(self):
        paths = {"layer.txt": "layer", "injected.tsv": "100\t0\t110\t0\n",
                 "client.log": "commit\t1\ttouch\t0\t120\t130\nack\t1\t140\t0\t0\n",
                 "ring-1.txt": "16666667\n100 160 145\n"}
        for name, data in paths.items():
            (self.work / name).write_text(data)
        event = {"Queue": 140, "AcquireFenceSignaled": 145, "Latch": 150, "PresentFenceSignaled": 160}
        frames = {(1, 1): event, (2, 2): {"Queue": 141}}
        with patch.dict(TOUCH["FRAME_TRACE"], read_trace=lambda *_: frames):
            def analyze():
                return list(TOUCH["analyze"]("", "anland", self.work, unique_ack=True))
            self.assertEqual(analyze()[0][-2:], (160, "trace+ring"))
            frames[2, 2]["Queue"] = 130
            self.assertEqual(analyze(), [])  # two queues inside the inclusive window
            del frames[2, 2], event["AcquireFenceSignaled"]
            self.assertEqual(analyze(), [])

    def test_import_tar(self):
        base, output, config = [self.work / name for name in ("base.tar", "out.tar", "config")]
        config.write_bytes(b"config\n")
        with tarfile.open(base, "w:") as archive:
            archive.addfile(tarfile.TarInfo("container.config"))
            parent = tarfile.TarInfo("./etc")
            parent.type = tarfile.DIRTYPE
            archive.addfile(parent)
            end = archive.offset
        script = ROOT / "scripts/repack-v2-ubuntu-add-file.py"

        def append(source, dest, target):
            return subprocess.run([sys.executable, "-B", script, source, config, dest, target,
                                   "--mtime", "123"], capture_output=True)

        result = append(base, "etc/test", output)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(base.read_bytes()[:end], output.read_bytes()[:end])
        with tarfile.open(output) as archive:
            self.assertEqual(archive.extractfile("./etc/test").read(), config.read_bytes())
        self.assertNotEqual(append(output, "etc/test", self.work / "dup").returncode, 0)
        self.assertNotEqual(append(base, "missing/test", self.work / "missing").returncode, 0)
        self.assertNotEqual(append(base, "etc/other", output).returncode, 0)
        invalid = self.work / "invalid"
        self.assertNotEqual(append(base, "etc/" + "x" * 101, invalid).returncode, 0)
        self.assertFalse(invalid.exists())
        with base.open("ab") as f:
            f.write(b"trailing garbage")
        self.assertNotEqual(append(base, "etc/test", self.work / "bad").returncode, 0)

    def test_tar_global_pax(self):
        # Global uid applies even to our appended USTAR header.
        for uid in ("0", "123"):
            base, output = self.work / f"base{uid}", self.work / f"out{uid}"
            with tarfile.open(base, "w:", pax_headers={"uid": uid}) as archive:
                archive.addfile(tarfile.TarInfo("container.config"))
            script = ROOT / "scripts/repack-v2-ubuntu-obex.py"
            result = subprocess.run([sys.executable, "-B", script, base, script, output,
                                     "--mtime", "123"], capture_output=True)
            self.assertEqual(result.returncode == 0, uid == "0", result.stderr)
            if uid != "0":
                self.assertIn(b"Unexpected tar metadata", result.stderr)

    def test_session(self):
        subprocess.run(["bash", "-euc", """
            source scripts/mmga-v2-device.sh
            export MMGA_GPU_FAULT_STATE=$1
            identity_mock='00000000-0000-0000-0000-000000000000 42 123'
            mmga_container_identity() { echo "$identity_mock"; }
            mmga_track_container
            same_container
            for identity_mock in "$boot 42 999" "$boot 43 123" "$boot 1 123" "changed 42 123"; do
                if same_container; then exit 1; fi
            done
            if mmga_track_container 2>/dev/null; then exit 1; fi
        """, "bash", self.work], cwd=ROOT, check=True)

    def test_media_supervisor(self):
        subprocess.run(["sh", "-ec", """
            . android/media-bridge/lifecycle.sh
            exec 7<"$1"
            for state in Z X S; do
                echo "State: $state" >"$1/status"
                if supervisor_active; then test "$state" = S; else test "$state" != S; fi
            done
            exec 7<&-
            if supervisor_active; then exit 1; fi
        """, "sh", self.work], cwd=ROOT, check=True)


if __name__ == "__main__":
    unittest.main()
