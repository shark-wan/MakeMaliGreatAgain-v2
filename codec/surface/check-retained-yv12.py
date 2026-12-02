#!/usr/bin/env python3
"""Verify the retained-buffer control's release order, pressure and pixel layers."""

import argparse
import json
import re
from pathlib import Path


def require(condition, message):
    if not condition:
        raise ValueError(message)


def records(log, pattern):
    return [(match.start(), *match.groups()) for match in re.finditer(pattern, log, re.MULTILINE)]


def verify(log, layouts, reference, frames):
    held = (1, 2, 3)
    phases = ("after_output_eos", "after_codec_release")
    require(frames > len(held), "pressure requires outputs after the held frames")
    frame_size, remainder = divmod(len(reference), frames)
    require(frame_size and not remainder, "invalid packed reference frame count")
    frame_bytes = memoryview(reference)
    require(len({frame_bytes[i:i + frame_size] for i in range(0, len(reference), frame_size)}) == frames,
            "pressure fixture needs distinct reference frames")

    outputs = records(log, r"^frame=(\d+) pts_us=(\d+) flags=0x[0-9a-f]+ slot=(\d+)$")
    inputs = records(log, r"^input_submitted frame=(\d+) pts_us=(\d+)$")
    released = records(log, r"^slot_released frame=(\d+) slot=(\d+)$")
    objects = records(log, r"^buffer frame=(\d+) dmabuf fd_index=\d+ size=(\d+) dev=(\d+) ino=(\d+)$")
    expected_frames = list(range(1, frames + 1))
    require([int(row[1]) for row in inputs] == expected_frames and
            [int(row[1]) for row in outputs] == expected_frames and
            [int(row[1]) for row in released] == expected_frames and
            [int(row[1]) for row in objects] == expected_frames, "incomplete outputs, releases or DMA-BUFs")
    output_pts = {row[2] for row in outputs}
    input_at = {pts: position for position, _, pts in inputs}
    require(len(output_pts) == frames and output_pts == input_at.keys(), "input and output PTS differ")
    require(all(input_at[pts] < position for position, _, pts, _ in outputs), "output preceded its input")

    sequence = [row[0] for group in zip(outputs, objects, released) for row in group]
    require(sequence == sorted(sequence) and all(out[3] == free[2] for out, free in zip(outputs, released)),
            "each inspected output must precede its slot release and the next inspection")
    for frame in expected_frames:
        layout = layouts[f"buffer frame={frame}"]
        require(layout["fourcc"] == "YV12" and layout["modifier"] == "0x0000000000000000",
                f"frame {frame} requires linear YV12")

    checkpoints = records(log, r"^retained_checkpoint=(after_output_eos|after_codec_release)$")
    holds = records(log, r"^retained phase=hold frame=(\d+) dev=(\d+) ino=(\d+)$")
    require([phase for _, phase in checkpoints] == list(phases) and
            released[-1][0] < checkpoints[0][0] < checkpoints[1][0], "missing ordered codec checkpoints")
    require([int(row[1]) for row in holds] == list(held), "incorrect held-frame set")
    old_identities = {(dev, ino) for _, _, dev, ino in holds}
    require(len(old_identities) == len(held), "held DMA-BUF identities overlap")

    for (hold_at, frame_text, dev, ino), original, free in zip(holds, objects, released):
        frame = int(frame_text)
        require(original[0] < hold_at < free[0] and original[-2:] == (dev, ino),
                f"frame {frame} must be retained before its slot release")
        later = [int(row[1]) for row in outputs[len(held):] if row[3] == free[2]]
        require(later, f"retained frame {frame} slot was not reused during pressure")
        print(f"hold frame={frame} slot={free[2]} dev={dev} ino={ino} later_slot_uses={len(later)} "
              f"first_later_frame={later[0]}")
    later_objects = {(row[3], row[4]) for row in objects[len(held):]}
    require(not later_objects.intersection(old_identities), "a later output reused a retained DMA-BUF")
    later_inputs = sum(position > released[len(held) - 1][0] for position in input_at.values())
    require(later_inputs, "no new codec input was submitted while all three DMA-BUF FDs were detached")
    print(f"pressure later_inputs={later_inputs} outputs={frames - len(held)} "
          f"distinct_later_objects={len(later_objects)} "
          f"held_fds={len(held)} held_object_bytes={sum(int(row[2]) for row in objects[:len(held)])} "
          "retained_object_aliases=0")

    checks = [("hold", "buffer", [(obj[0], hold[0]) for obj, hold in zip(objects, holds)])]
    for i, phase in enumerate(phases):
        identities = records(log, rf"^retained phase={phase} frame=(\d+) dev=(\d+) ino=(\d+)$")
        end = checkpoints[i + 1][0] if i + 1 < len(phases) else len(log)
        require([row[1:] for row in identities] == [row[1:] for row in holds] and
                all(checkpoints[i][0] < row[0] < end for row in identities),
                f"retained DMA-BUF identity or checkpoint order changed at {phase}")
        checks.append((phase, f"retained phase={phase}", [(row[0], end) for row in identities]))

    for phase, prefix, windows in checks:
        samples = {name: 0 for name in "YVU"}
        for frame, (start, end) in zip(held, windows):
            planes = layouts[f"buffer frame={frame}"]["plane_layouts"]
            require(len(planes) == 3, f"expected three planes for frame {frame}")
            matches = records(log, rf"^{prefix} frame={frame} pixels plane=([YVU]) samples=(\d+) "
                              r"mismatches=(\d+) max_delta=(\d+)$")
            require([row[1] for row in matches] == list("YVU"), f"incomplete pixel read at {phase}, frame {frame}")
            for (position, name, count, mismatches, delta), plane in zip(matches, planes):
                require(start < position < end and int(count) == plane["width_samples"] * plane["height_samples"]
                        and mismatches == delta == "0", f"pixel verification failed at {phase}, frame {frame}, {name}")
                samples[name] += int(count)
        print(f"readback phase={phase} held_frames={len(held)} "
              + " ".join(f"{plane}_bytes={count}" for plane, count in samples.items())
              + f" total_bytes={sum(samples.values())} mismatches=0")
    print("RETAINED_YV12_RESULT=PASS")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("mapper_json", type=Path)
    parser.add_argument("reference", type=Path)
    parser.add_argument("frames", type=int)
    args = parser.parse_args()
    try:
        verify(args.log.read_text(), json.loads(args.mapper_json.read_text()), args.reference.read_bytes(), args.frames)
    except (KeyError, OSError, ValueError) as error:
        parser.exit(1, f"{parser.prog}: {error}\n")


if __name__ == "__main__":
    main()
