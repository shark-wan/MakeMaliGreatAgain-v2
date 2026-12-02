#!/usr/bin/env python3
import pathlib
import sys
import tarfile

source = pathlib.Path(sys.argv[1])
output = pathlib.Path(sys.argv[2])
profile = pathlib.Path(sys.argv[3])
replacements = {
    './usr/local/sbin/mmga-droidspaces-desktop': profile / 'mmga-droidspaces-desktop',
    './etc/systemd/system/mmga-droidspaces-desktop.service': profile / 'mmga-droidspaces-desktop.service',
}
block = tarfile.BLOCKSIZE
with tarfile.open(source, 'r:') as archive:
    changes = {member.name: member for member in archive if member.name in replacements}
assert changes.keys() == replacements.keys()
with source.open('rb') as old, output.open('xb') as new:
    def copy_until(offset):
        while old.tell() < offset:
            data = old.read(min(1024 * 1024, offset - old.tell()))
            assert data
            new.write(data)
    for name, member in sorted(changes.items(), key=lambda entry: entry[1].offset_data):
        assert member.isfile() and 'size' not in member.pax_headers
        copy_until(member.offset_data - block)
        header = bytearray(old.read(block))
        assert int(header[124:136].strip(b'\0 '), 8) == member.size
        payload = replacements[name].read_bytes()
        header[124:136] = f'{len(payload):011o}\0'.encode('ascii')
        header[148:156] = b' ' * 8
        header[148:156] = f'{sum(header):06o}\0 '.encode('ascii')
        new.write(header)
        new.write(payload)
        new.write(b'\0' * (-len(payload) % block))
        old.seek(member.offset_data + (member.size + block - 1) // block * block)
        print(f'{name}\t{member.size}\t{len(payload)}')
    copy_until(source.stat().st_size)
    new.write(b'\0' * (-new.tell() % tarfile.RECORDSIZE))
