#!/usr/bin/env python3

"""Own one Android kernel log stream and terminate the scoped test on faults."""

import os
from pathlib import Path
import re
import shlex
import signal
import subprocess
import sys
import threading
import time


BOOT_PATH = "/proc/sys/kernel/random/boot_id"
TIMESTAMP = re.compile(r"^\[\s*(\d+\.\d+)\]")


class GpuGuard:
    def __init__(self, owner, serial, expected_boot, output, fault_pattern):
        self.adb = ["adb", "-s", serial, "shell", "-n", "-T"]
        self.su = False
        if self.device("id -u").strip() != "0":
            self.su = True
            if self.device("id -u").strip() != "0":
                raise ValueError("The GPU guard requires Android root access.")
        self.owner = os.pidfd_open(owner)
        self.expected_boot = expected_boot
        self.output = Path(output)
        self.pattern = re.compile(
            fault_pattern.replace("[:alnum:]", "A-Za-z0-9").replace("[[:space:]]", r"\s"),
            re.IGNORECASE,
        )
        default_state = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state")
        self.quarantine = Path(os.environ.get("MMGA_GPU_FAULT_STATE") or default_state / "mmga/gpu-fault-boots")
        self.lock = threading.Lock()
        self.stream_state = threading.Condition()
        self.stream_timestamp = -1.0
        self.stream_closed = False
        self.finishing = threading.Event()
        self.ready = False
        self.failed = False
        self.last_failure = 0

    def save(self, name, content):
        (self.output / name).write_text(content, encoding="utf-8")

    def observed_boot(self):
        return self.device(f"cat {BOOT_PATH}").strip()

    def device_command(self, command):
        remote = shlex.join(["su", "-c", command]) if self.su else command
        return [*self.adb, remote]

    def device(self, command):
        result = subprocess.run(
            self.device_command(command), check=True, timeout=3, capture_output=True,
            text=True, encoding="utf-8", errors="replace",
        )
        return result.stdout

    def report_failure(self, reason, *, kernel_fault=False):
        with self.lock:
            first = not self.failed
            self.failed = True
            if first:
                self.last_failure = time.monotonic()
                if self.ready:
                    try:
                        signal.pidfd_send_signal(self.owner, signal.SIGTERM)
                    except ProcessLookupError:
                        self.finishing.set()
            print(reason, flush=True)
            if first:
                self.save("gpu-guard-failed", reason + "\n")
            if kernel_fault and not (self.output / "fault-first.txt").exists():
                self.save("fault-first.txt", reason + "\n")
                try:
                    self.quarantine.mkdir(mode=0o700, parents=True, exist_ok=True)
                    (self.quarantine / self.expected_boot).write_text(reason + "\n", encoding="utf-8")
                except OSError as error:
                    print(f"Could not persist the boot quarantine: {error}", flush=True)

    def collect_stream(self, stream, log):
        try:
            for line in stream.stdout:
                log.write(line)
                if self.pattern.search(line):
                    self.report_failure(line.rstrip(), kernel_fault=True)
                if match := TIMESTAMP.match(line):
                    with self.stream_state:
                        self.stream_timestamp = max(self.stream_timestamp, float(match[1]))
                        self.stream_state.notify_all()
        except (OSError, ValueError) as error:
            self.report_failure(f"Kernel log stream failed: {error}")
        finally:
            if not self.finishing.is_set():
                self.report_failure("Kernel log stream closed before test cleanup.")
            with self.stream_state:
                self.stream_closed = True
                self.stream_state.notify_all()

    def wait_for_stream(self, timestamp):
        with self.stream_state:
            self.stream_state.wait_for(
                lambda: self.stream_closed or self.stream_timestamp >= timestamp, timeout=3,
            )
            return not self.stream_closed and self.stream_timestamp >= timestamp

    def check_boot(self):
        actual = self.observed_boot()
        if actual != self.expected_boot:
            self.report_failure(f"Android boot changed from {self.expected_boot} to {actual or '(empty)'}.")
            return False
        return True

    def poll_boot(self):
        while not self.finishing.wait(1):
            try:
                if not self.check_boot():
                    return
            except (OSError, subprocess.SubprocessError) as error:
                self.report_failure(f"Android boot ID is unavailable: {error}")
                return

    def snapshot(self, phase):
        boot = self.observed_boot()
        self.save(f"boot-{phase}.txt", boot + "\n")
        dmesg = self.device("dmesg")
        if not dmesg.strip():
            raise ValueError(f"dmesg-{phase} was empty")
        self.save(f"dmesg-{phase}.log", dmesg)
        confirmed_boot = self.observed_boot()
        self.save(f"boot-{phase}-confirm.txt", confirmed_boot + "\n")
        faults = [line for line in dmesg.splitlines(keepends=True) if self.pattern.search(line)]
        self.save(f"faults-{phase}.txt", "".join(faults))
        if boot != self.expected_boot or confirmed_boot != self.expected_boot:
            self.report_failure(
                f"Android dmesg {phase} boot IDs were {boot or '(empty)'} and "
                f"{confirmed_boot or '(empty)'}, expected {self.expected_boot}."
            )
            return ""
        if faults:
            self.report_failure(faults[0].rstrip(), kernel_fault=True)
        return dmesg

    def write_increment(self, before, after, log):
        # Android's fixed-size dmesg ring can roll over during the test. Use the
        # live stream for the missing interval and the snapshots for its edges.
        seen = set(before.splitlines())
        initial = [float(match[1]) for line in seen if (match := TIMESTAMP.match(line))]
        lower_bound = max(initial, default=-1)
        increment = []
        for line in (log + "\n" + after).splitlines():
            match = TIMESTAMP.match(line)
            if not match or float(match[1]) < lower_bound or line in seen:
                continue
            seen.add(line)
            increment.append((float(match[1]), line))
        with (self.output / "dmesg-increment.log").open("x", encoding="utf-8") as target:
            for _, line in sorted(increment, key=lambda entry: entry[0]):
                target.write(line + "\n")

    def run(self):
        before = ""
        after = ""
        heartbeat = None
        stopping = self.output / "gpu-guard-stop"
        with (self.output / "dmesg-live.log").open("x", buffering=1, encoding="utf-8") as log, \
                (self.output / "dmesg-stream-errors.txt").open("x", encoding="utf-8") as errors:
            command = f'test "$(cat {BOOT_PATH})" = {self.expected_boot} && exec dmesg -w'
            with subprocess.Popen(self.device_command(command), stdout=subprocess.PIPE, stderr=errors,
                                  encoding="utf-8", errors="replace") as stream:
                receiver = threading.Thread(target=self.collect_stream, args=(stream, log))
                receiver.start()
                try:
                    if not self.wait_for_stream(0):
                        self.report_failure("Kernel log stream did not emit a timestamped record.")
                    before = self.snapshot("before")
                    timestamps = [float(match[1]) for line in before.splitlines() if (match := TIMESTAMP.match(line))]
                    if not timestamps or not self.wait_for_stream(max(timestamps)):
                        self.report_failure("Kernel log stream did not reach the preflight snapshot.")
                    with self.lock:
                        if not self.failed and not stopping.exists():
                            self.save("gpu-guard-ready", self.expected_boot + "\n")
                            self.ready = True
                    if self.ready:
                        heartbeat = threading.Thread(target=self.poll_boot)
                        heartbeat.start()
                        while not stopping.exists() and not self.finishing.wait(0.05):
                            # Treat unexpected caller exit as loss of workload ownership.
                            try:
                                signal.pidfd_send_signal(self.owner, 0)
                            except ProcessLookupError:
                                self.report_failure("GPU test owner exited without finalizing the guard.")
                                break
                    if self.failed:
                        time.sleep(max(0, 5 - (time.monotonic() - self.last_failure)))
                    after = self.snapshot("after")
                except (OSError, subprocess.SubprocessError, ValueError) as error:
                    self.report_failure(f"Could not complete GPU guard verification: {error}")
                finally:
                    if self.failed:
                        time.sleep(max(0, 5 - (time.monotonic() - self.last_failure)))
                    self.finishing.set()
                    if heartbeat is not None:
                        heartbeat.join()
                    stream.terminate()
                    try:
                        stream.wait(timeout=2)
                    except subprocess.TimeoutExpired:
                        stream.kill()
                    receiver.join(timeout=3)
        if before:
            self.write_increment(before, after, (self.output / "dmesg-live.log").read_text(encoding="utf-8"))
        return self.failed or not self.ready


def ignore_group_signal(_signum, _frame):
    pass


def main():
    owner, serial, expected_boot, output, pattern = sys.argv[1:]
    # The shell owns cancellation and writes the stop marker after stopping its
    # workload. Keep the guard alive if the terminal signals the process group.
    signal.signal(signal.SIGINT, ignore_group_signal)
    signal.signal(signal.SIGTERM, ignore_group_signal)
    guard = GpuGuard(int(owner), serial, expected_boot, output, pattern)
    try:
        return guard.run()
    finally:
        os.close(guard.owner)


if __name__ == "__main__":
    sys.exit(main())
