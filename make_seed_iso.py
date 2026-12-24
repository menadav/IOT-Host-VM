#!/usr/bin/env python3
"""Write a minimal ISO 9660 CD labelled CIDATA, without any extra package.

cloud-init looks for a CD with that label on first boot.
Usage: make_seed_iso.py OUTPUT FILE...
"""
import os
import struct
import sys

SECTOR = 2048
PATH_TABLE_LE, PATH_TABLE_BE, ROOT_DIR, FIRST_FILE = 18, 19, 20, 21
DATE = bytes([126, 1, 1, 0, 0, 0, 0])  # 2026-01-01


def both(fmt, value):
    """ISO 9660 stores numbers twice: little-endian, then big-endian."""
    return struct.pack("<" + fmt, value) + struct.pack(">" + fmt, value)


def pad(data):
    return data + bytes(-len(data) % SECTOR)


def record(name, sector, size, is_dir=False):
    """One directory entry."""
    body = (b"\0" + both("I", sector) + both("I", size) + DATE
            + bytes([2 if is_dir else 0, 0, 0]) + both("H", 1)
            + bytes([len(name)]) + name)
    if len(body) % 2 == 0:  # the length byte makes the total even
        body += b"\0"
    return bytes([len(body) + 1]) + body


def volume_descriptor(total_sectors, path_table_size):
    data = (b"\x01CD001\x01\0" + b" " * 32 + b"CIDATA".ljust(32) + bytes(8)
            + both("I", total_sectors) + bytes(32)
            + both("H", 1) + both("H", 1) + both("H", SECTOR)
            + both("I", path_table_size)
            + struct.pack("<II", PATH_TABLE_LE, 0)
            + struct.pack(">II", PATH_TABLE_BE, 0)
            + record(b"\0", ROOT_DIR, SECTOR, is_dir=True)
            + b" " * (128 * 4 + 37 * 3)
            + (b"0" * 16 + b"\0") * 4 + b"\x01\0")
    return pad(data)


def build_iso(paths):
    entries = record(b"\0", ROOT_DIR, SECTOR, True) + record(b"\1", ROOT_DIR, SECTOR, True)
    contents = b""
    for path in sorted(paths, key=os.path.basename):
        with open(path, "rb") as file:
            data = file.read()
        name = os.path.basename(path).upper().encode() + b".;1"
        entries += record(name, FIRST_FILE + len(contents) // SECTOR, len(data))
        contents += pad(data)

    path_table = b"\x01\0" + struct.pack("<I", ROOT_DIR) + struct.pack("<H", 1) + b"\0\0"
    path_table_be = b"\x01\0" + struct.pack(">I", ROOT_DIR) + struct.pack(">H", 1) + b"\0\0"
    total = FIRST_FILE + len(contents) // SECTOR
    return (bytes(16 * SECTOR) + volume_descriptor(total, len(path_table))
            + pad(b"\xffCD001\x01") + pad(path_table) + pad(path_table_be)
            + pad(entries) + contents)


if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    with open(sys.argv[1], "wb") as output:
        output.write(build_iso(sys.argv[2:]))
