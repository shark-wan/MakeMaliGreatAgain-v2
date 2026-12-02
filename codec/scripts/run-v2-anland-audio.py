#!/usr/bin/env python3
"""Play known PCM markers over Anland and detect them through the tablet mic."""

import argparse
import array
import json
import math
import os
from pathlib import Path
import subprocess
import sys
import time
import wave


RATE = 48000
TONES = (697, 1209, 941, 697)
WINDOW = RATE // 10
FREQUENCIES = tuple(sorted(set(TONES)))
FFMPEG = ["ffmpeg", "-hide_banner", "-nostdin", "-loglevel", "error", "-xerror"]


def write_signal(path):
    samples = array.array("h")
    for frequency in TONES:
        for index in range(RATE // 2):
            envelope = min(index, RATE // 2 - 1 - index, RATE // 100) / (RATE // 100)
            sample = round(4900 * envelope * math.sin(math.tau * frequency * index / RATE))
            samples.extend((sample, sample))
        samples.extend([0] * (2 * RATE // 5))
    if sys.byteorder == "big":
        samples.byteswap()
    with wave.open(str(path), "wb") as signal:
        signal.setparams((2, 2, RATE, 0, "NONE", "not compressed"))
        signal.writeframes(samples.tobytes())


def tone_power(samples, coefficient):
    previous = older = 0.0
    for value in samples:
        value += coefficient * previous - older
        older, previous = previous, value
    return max(0, previous * previous + older * older - coefficient * previous * older)


def verify(path):
    with wave.open(str(path), "rb") as signal:
        if (signal.getnchannels(), signal.getsampwidth(), signal.getframerate()) != (1, 2, RATE):
            raise ValueError("capture must be 48 kHz mono S16LE PCM")
        if not 4 * RATE <= signal.getnframes() <= 9 * RATE:
            raise ValueError("expected 4 to 9 seconds of capture")
        samples = array.array("h", signal.readframes(signal.getnframes()))
    if sys.byteorder == "big":
        samples.byteswap()

    coefficients = {tone: 2 * math.cos(math.tau * tone / RATE) for tone in FREQUENCIES}
    windows = []
    for start in range(0, len(samples) - WINDOW + 1, WINDOW):
        chunk = samples[start:start + WINDOW]
        energy = sum(sample * sample for sample in chunk)
        ranked = sorted(
            ((tone_power(chunk, coefficients[tone]), tone) for tone in FREQUENCIES),
            reverse=True,
        )
        power, tone = ranked[0]
        # Reject silence, broadband noise, and windows with competing markers.
        strong = energy >= WINDOW * 5**2 and power >= energy * WINDOW / 10
        windows.append(tone if strong and power >= 10 * ranked[1][0] else None)

    events = []
    for index in range(1, len(windows)):
        tone = windows[index]
        if tone is not None and tone == windows[index - 1] and (index == 1 or tone != windows[index - 2]):
            events.append({"hz": tone, "capture_seconds": (index - 1) * WINDOW / RATE})
    observed = [event["hz"] for event in events]
    return {"result": "pass" if observed == list(TONES) else "fail", "expected_hz": TONES, "markers": events}


def run(output):
    if os.geteuid() == 0:
        raise ValueError("run in the Anland desktop session as MMGA")
    output.mkdir()
    signal = output / "speaker.wav"
    capture = output / "mic.wav"
    write_signal(signal)
    recording = [*FFMPEG, "-f", "pulse", "-sample_rate", str(RATE), "-channels", "1",
                 "-i", "anland-mic", "-t", "7", "-c:a", "pcm_s16le", str(capture)]
    # Pace playback so FFmpeg cannot queue and discard most of this short clip on exit.
    playback = [*FFMPEG, "-re", "-i", str(signal), "-f", "pulse", "-device", "anland-speaker",
                "-buffer_duration", "100", "mmga-audio-check"]
    with (output / "mic.log").open("w") as mic_log, (output / "speaker.log").open("w") as speaker_log:
        with subprocess.Popen(["timeout", "-k", "1s", "12s", *recording], stderr=mic_log) as recorder:
            time.sleep(1)
            if recorder.poll() is not None:
                raise ValueError(f"microphone capture exited early, see {output / 'mic.log'}")
            subprocess.run(playback, stderr=speaker_log, timeout=9, check=True)
            if recorder.wait() != 0:
                raise ValueError(f"microphone capture failed, see {output / 'mic.log'}")
    return verify(capture)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--run", type=Path, metavar="NEW_RESULT_DIR", help="play a tone and capture the physical microphone")
    mode.add_argument("--verify", type=Path, metavar="MIC_WAV", help="reanalyze an existing capture")
    args = parser.parse_args()
    try:
        report = run(args.run) if args.run else verify(args.verify)
    except (OSError, ValueError, subprocess.SubprocessError, wave.Error) as error:
        parser.exit(1, f"Audio check failed: {error}\n")
    result = json.dumps(report, indent=2) + "\n"
    if args.run:
        (args.run / "result.json").write_text(result)
    print(result, end="")
    return int(report["result"] != "pass")


if __name__ == "__main__":
    sys.exit(main())
