#!/usr/bin/env python3
"""Check every module import CRC and the BTF layouts used by its code."""

import re
import struct
import subprocess
import sys
from pathlib import Path


LAYOUTS = {
    "arch_probe_insn",
    "arch_specific_insn",
    "hlist_node",
    "kernel_param",
    "kernel_param_ops",
    "kprobe",
    "list_head",
    "module",
    "module_layout",
    "new_utsname",
    "pid_type",
    "pt_regs",
    "task_struct",
    "user_pt_regs",
    "uts_namespace",
}


def run(*args):
    return subprocess.check_output(args, text=True)


def require(condition, message):
    if not condition:
        sys.exit(message)


def btf_layouts(path):
    layouts = {name: [] for name in LAYOUTS}
    fields = None
    for line in run("bpftool", "btf", "dump", "file", path, "format", "raw").splitlines():
        if not line.startswith("\t"):
            fields = None
            match = re.match(r"\[\d+\] (STRUCT|ENUM) '([^']+)' (.*)", line)
            if match and match[2] in layouts:
                fields = [(match[1], match[3])]
                layouts[match[2]].append(fields)
        elif fields is not None:
            fields.append((re.sub(r" type_id=\d+", "", line.strip()),))
    return {name: sorted(versions) for name, versions in layouts.items()}


def kernel_export_crcs(path, imports):
    image = path.read_bytes()
    section = re.search(
        r"^\s*\[\s*\d+\]\s+\.kernel\s+PROGBITS\s+"
        r"([0-9a-f]+)\s+([0-9a-f]+)\s+([0-9a-f]+)",
        run("readelf", "-W", "-S", path),
        re.MULTILINE,
    )
    require(section, "Missing .kernel in recovered dsext ELF")
    base, offset, size = (int(value, 16) for value in section.groups())

    def file_offset(address, length):
        relative = address - base
        require(0 <= relative <= size - length, "dsext export is outside .kernel")
        return offset + relative

    symbols = {}
    for line in run("nm", "--defined-only", path).splitlines():
        fields = line.split(maxsplit=2)
        if len(fields) == 3:
            address, _, name = fields
            symbols.setdefault(name, set()).add(int(address, 16))

    def table_range(name):
        start, = symbols[f"__start_{name}"]
        stop, = symbols[f"__stop_{name}"]
        return start, stop

    result = {}
    for suffix in ("", "_gpl"):
        start, stop = table_range("__ksymtab" + suffix)
        crc_start, crc_stop = table_range("__kcrctab" + suffix)
        require(
            (stop - start) % 12 == 0 and (stop - start) // 12 * 4 == crc_stop - crc_start,
            f"dsext symbol/CRC table sizes disagree for {suffix or 'regular'} exports",
        )
        for index, address in enumerate(range(start, stop, 12)):
            value, name_offset, _ = struct.unpack_from(
                "<iii", image, file_offset(address, 12)
            )
            name_at = file_offset(address + 4 + name_offset, 1)
            name_end = image.index(b"\0", name_at, offset + size)
            name = image[name_at:name_end].decode("ascii")
            if name in imports:
                require(name not in result, f"Duplicate dsext export {name}")
                require(address + value in symbols.get(name, ()), f"Unexpected address for {name}")
                crc_at = file_offset(crc_start + index * 4, 4)
                result[name], = struct.unpack_from("<I", image, crc_at)
    return result


def crcs_from_text(text):
    return {
        name: int(crc, 16)
        for crc, name in (line.split() for line in text.splitlines())
    }


def main(module, prepared_kernel, device_btf, dsext_elf, vendor_export_file):
    prepared_layouts = btf_layouts(prepared_kernel)
    device_layouts = btf_layouts(device_btf)
    for name, layouts in device_layouts.items():
        require(layouts and layouts == prepared_layouts[name], f"BTF layout differs for {name}")
    print(f"Matched {len(device_layouts)} BTF types and their duplicate layouts")
    require(
        not re.search(r"\s\.BTF(?:\.ext)?\s", run("readelf", "-W", "-S", module)),
        "Candidate still carries tree-specific split BTF",
    )

    vermagic = run("modinfo", "-F", "vermagic", module).split(maxsplit=1)
    require(
        len(vermagic) == 2 and vermagic[1].strip() == "SMP preempt mod_unload modversions aarch64",
        "Module vermagic features differ from dsext",
    )
    require(
        run("modinfo", "-F", "depends", module).strip() == "mali_kbase_mt6897_r44",
        "Candidate does not have the expected vendor driver dependency",
    )
    print(f"Matched vermagic feature suffix ({vermagic[1].strip()})")

    imports = crcs_from_text(run("modprobe", "--dump-modversions", module))
    undefined = {line.split()[-1] for line in run("nm", "-u", module).splitlines()}
    require(imports.keys() == undefined | {"module_layout"}, "Missing or excess import CRC entries")
    anchor = "kbase_sync_single_for_cpu"
    expected = kernel_export_crcs(dsext_elf, imports.keys() - {anchor})
    vendor = crcs_from_text(vendor_export_file.read_text())
    expected[anchor] = vendor[anchor]
    for name, crc in imports.items():
        require(crc == expected.get(name), f"CRC differs or export is missing for {name}")
        print(f"{crc:#010x}\t{name}")
    print(f"Matched all {len(imports)} import CRCs")


if __name__ == "__main__":
    main(*map(Path, sys.argv[1:]))
