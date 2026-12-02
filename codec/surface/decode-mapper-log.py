#!/usr/bin/env python3
"""Decode Stable-C mapper metadata emitted by surface-mapper-probe."""

import argparse
import collections
import json
import re
import struct
from pathlib import Path


METADATA_NAMESPACE = b"android.hardware.graphics.common.StandardMetadataType"
COMPONENT_NAMESPACE = b"android.hardware.graphics.common.PlaneLayoutComponentType"
LAYOUT_FIELDS = (
    "offset_bytes", "sample_bits", "stride_bytes", "width_samples",
    "height_samples", "size_bytes", "horizontal_subsampling", "vertical_subsampling",
)
FIELD_IDS = {"fourcc": 7, "modifier": 8, "allocation_size": 10, "plane_layouts": 15}
AB24_EXPORT_TAGS = ("export-rgba-render", "export-rgba-render-cpu")
LINEAR = "0x0000000000000000"
ARM_AFBC_RGBA = "0x0800000000000351"
INT32_MAX = (1 << 31) - 1
RECORD = re.compile(
    r"^(control|buffer frame=[0-9]+|export-(?:rgba|yuv)-[a-z-]+) "
    r"mapper key=(\w+) size=(-?[0-9]+)(?: hex=(\w+))?$"
)
BUFFER = re.compile(
    r"^(export-rgba-[a-z-]+) actual width=(\d+) height=(\d+) stride=(\d+) "
    r"format=0x1 usage=0x[0-9a-f]+$"
)
DMA_BUF = re.compile(
    r"^(export-rgba-[a-z-]+) handle_fd=\d+ readlink=/dmabuf:.* stat=ok "
    r"mode=\S+ size=(\d+) dev=\d+ ino=\d+ duplicate=(no|yes)$"
)


class Metadata:
    def __init__(self, data):
        self.data = data
        self.position = 0

    def take(self, size):
        end = self.position + size
        if size < 0 or end > len(self.data):
            raise ValueError("truncated metadata")
        result = self.data[self.position:end]
        self.position = end
        return result

    def number(self, fmt="<q"):
        return struct.unpack(fmt, self.take(struct.calcsize(fmt)))[0]

    def typed_value(self, namespace):
        if self.take(self.number()) != namespace:
            raise ValueError("unexpected metadata namespace")
        return self.number()

    def count(self):
        count = self.number()
        if not 0 <= count <= 16:
            raise ValueError("unexpected plane or component count")
        return count


def decode(key, data):
    record = Metadata(data)
    if record.typed_value(METADATA_NAMESPACE) != FIELD_IDS[key]:
        raise ValueError("unexpected metadata type")
    if key == "fourcc":
        result = record.take(4).decode("ascii")
    elif key == "modifier":
        result = f"0x{record.number('<Q'):016x}"
    elif key == "allocation_size":
        result = record.number("<Q")
    else:
        planes = []
        for _ in range(record.count()):
            components = [
                {
                    "type": record.typed_value(COMPONENT_NAMESPACE),
                    "offset_bits": record.number(),
                    "size_bits": record.number(),
                }
                for _ in range(record.count())
            ]
            plane = {name: record.number() for name in LAYOUT_FIELDS}
            plane["components"] = components
            planes.append(plane)
        result = planes
    if record.position != len(record.data):
        raise ValueError("trailing metadata bytes")
    return result


def decode_records(lines):
    decoded = collections.defaultdict(dict)
    for number, line in enumerate(lines, 1):
        match = RECORD.fullmatch(line)
        if not match:
            continue
        tag, key, size, encoded = match.groups()
        try:
            if encoded is None or key not in FIELD_IDS or key in decoded[tag]:
                raise ValueError("missing, unknown, or duplicate metadata")
            data = bytes.fromhex(encoded)
            if len(data) != int(size):
                raise ValueError("invalid metadata size")
            decoded[tag][key] = decode(key, data)
        except ValueError as error:
            raise ValueError(f"line {number}: {error}") from error
    if not decoded or any(fields.keys() != FIELD_IDS.keys() for fields in decoded.values()):
        raise ValueError("incomplete mapper records")
    return decoded


def validate_ab24(record, dimensions, object_size):
    width, height, stride = dimensions
    modifier = record["modifier"]
    allocation_size = record["allocation_size"]
    if record["fourcc"] != "AB24" or modifier not in (LINEAR, ARM_AFBC_RGBA):
        raise ValueError("not an accepted exact AB24 FourCC/modifier pair")
    if not (0 < width <= stride <= INT32_MAX // 4 and 0 < height <= INT32_MAX):
        raise ValueError("invalid visible extent or stride")
    if not (0 < allocation_size <= object_size <= INT32_MAX):
        raise ValueError("allocation does not fit the reported DMA-BUF")
    if len(record["plane_layouts"]) != 1:
        raise ValueError("AB24 requires one plane")

    plane = record["plane_layouts"][0]
    pitch = plane["stride_bytes"]
    plane_height = plane["height_samples"]
    plane_size = plane["size_bytes"]
    components = sorted((c["type"], c["offset_bits"], c["size_bits"])
                        for c in plane["components"])
    # Stable-C standard PlaneLayoutComponentType values: R, G, B, A.
    if components != [(1024, 0, 8), (2048, 8, 8), (4096, 16, 8), (1 << 30, 24, 8)]:
        raise ValueError("unexpected AB24 channel bit layout")
    if not (plane["offset_bytes"] == 0 and plane["sample_bits"] == 32 and
            plane["horizontal_subsampling"] == plane["vertical_subsampling"] == 1 and
            width <= plane["width_samples"] <= stride and height <= plane_height and
            pitch == 4 * stride and 0 < plane_size <= allocation_size):
        raise ValueError("inconsistent AB24 plane layout")

    if modifier == LINEAR:
        if pitch * (plane_height - 1) + 4 * plane["width_samples"] > plane_size:
            raise ValueError("linear plane rows exceed the allocation")
    elif (stride % 128 or plane_height % 128 or
          (stride // 16) * (plane_height // 16) * 16 > plane_size):
        # The observed 16x16 AFBC modifier groups 32-bpp superblocks in 8x8 tiles.
        raise ValueError("AFBC superblock tile padding does not match the modifier")

    return {
        "width": width,
        "height": height,
        "fourcc": "AB24",
        "objects": [{"size_bytes": object_size, "modifier": modifier}],
        "planes": [{"object_index": 0, "offset_bytes": 0, "pitch_bytes": pitch}],
    }


def ab24_export_descriptors(lines, decoded):
    dimensions = collections.defaultdict(list)
    objects = collections.defaultdict(list)
    for line in lines:
        if match := BUFFER.fullmatch(line):
            dimensions[match[1]].append(tuple(map(int, match.groups()[1:])))
        if match := DMA_BUF.fullmatch(line):
            if match[3] == "yes":
                raise ValueError(f"{match[1]}: duplicate DMA-BUF")
            objects[match[1]].append(int(match[2]))

    descriptors = {}
    for tag in AB24_EXPORT_TAGS:
        if tag not in decoded:
            continue
        if len(dimensions[tag]) != 1 or len(objects[tag]) != 1:
            raise ValueError(f"{tag}: expected one actual extent and one DMA-BUF")
        try:
            descriptors[tag] = validate_ab24(decoded[tag], dimensions[tag][0], objects[tag][0])
        except ValueError as error:
            raise ValueError(f"{tag}: {error}") from error
    if not descriptors:
        raise ValueError("no AB24 export allocation records")
    return descriptors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--ab24-export", action="store_true",
                        help="emit validated offline DMA-BUF descriptors for AB24 targets")
    args = parser.parse_args()
    try:
        lines = args.log.read_text().splitlines()
        decoded = decode_records(lines)
        if args.ab24_export:
            decoded = ab24_export_descriptors(lines, decoded)
    except (OSError, ValueError) as error:
        parser.exit(1, f"{args.log}: {error}\n")
    print(json.dumps(decoded, indent=2))


if __name__ == "__main__":
    main()
