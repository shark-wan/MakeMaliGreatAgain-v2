# SPDX-License-Identifier: MIT
"""Rewrite the AV1 test fixture to inherit identical reference grain data."""

from pathlib import Path
import re
import sys


def read_trace(path):
    current = None
    frames = []
    for line in path.read_text().splitlines():
        if line.endswith("Frame Header"):
            current = {}
            frames.append(current)
        elif line.endswith("Tile Group"):
            current = None
        elif current is not None:
            match = re.search(r"\] +(\d+) +(\S+) +([01]+) = (-?\d+)$", line)
            if match:
                position, key, bits, value = match.groups()
                current[key] = (int(position), bits, int(value))
    return frames


def obus(data):
    pos = 0
    while pos < len(data):
        header = data[pos]
        assert header & 0x87 == 2
        start = pos
        pos += 1
        size = shift = 0
        while True:
            byte = data[pos]
            size |= (byte & 127) << shift
            pos += 1
            if byte < 128:
                break
            shift += 7
        end = pos + size
        assert end <= len(data)
        yield header, start, pos, end
        pos = end


def leb128(num):
    result = bytearray()
    while num >= 128:
        result.append((num & 127) | 128)
        num >>= 7
    result.append(num)
    return result


def grain_bits(frame):
    first = "num_y_points"
    last = "clip_to_restricted_range"
    return "".join(
        bits for where, bits, _ in frame.values()
        if frame[first][0] <= where <= frame[last][0]
    )


original, trace, target = map(Path, sys.argv[1:])
data = original.read_bytes()
frames = iter(read_trace(trace))
refs = [None] * 8
replaced = 0
with target.open("xb") as out:
    for header, start, body, end in obus(data):
        if header >> 3 != 6:
            out.write(data[start:end])
            continue
        frame = next(frames)
        values = {key: value for key, (_, _, value) in frame.items()}
        assert values["apply_grain"] == values["show_frame"] == 1
        grain = grain_bits(frame)
        reference_slots = {values.get(f"ref_frame_idx[{i}]") for i in range(7)}
        matched = next(
            (idx for idx in range(8) if idx in reference_slots and refs[idx] == grain),
            None,
        )
        if matched is not None and values["frame_type"] == 1:
            assert values["update_grain"] == 1
            skip = 8 * (body - start)
            first = frame["update_grain"][0] - skip
            end_bit = frame["clip_to_restricted_range"][0] - skip + 1
            old_header_size = (end_bit + 7) // 8
            old_bits = "".join(f"{byte:08b}" for byte in data[body:body + old_header_size])
            assert old_bits[first] == "1" and all(bit == "0" for bit in old_bits[end_bit:])
            new_bits = old_bits[:first] + f"0{matched:03b}"
            new_bits += "0" * (-len(new_bits) % 8)
            new_header = int(new_bits, 2).to_bytes(len(new_bits) // 8)
            tiles = data[body + old_header_size:end]
            out.write(bytes([header]) + leb128(len(new_header) + len(tiles)))
            out.write(new_header + tiles)
            replaced += 1
        else:
            out.write(data[start:end])
        refresh = values.get("refresh_frame_flags", 255)
        for idx in range(8):
            if refresh & (1 << idx):
                refs[idx] = grain
assert next(frames, None) is None
assert replaced > 0
print(f"replaced_grain_headers={replaced}")
