#!/usr/bin/env python3
"""Fingerprints of the code in an iPhone app's libraries.

    fingerprints.py write Runner.app   store them in the app, before signing
    fingerprints.py check Runner.app   fail if they do not match, after signing
    fingerprints.py print Runner.app

Only the machine code (__TEXT,__text) is hashed. Signing and Apple's encryption
change the files, but not this code once it is in memory, where Integrity.swift
hashes it again.
"""
import hashlib, pathlib, re, struct, sys

MARK, SIZE, ARM64 = b'VIBEINSTANTCHAT-FINGERPRINTS:', 1024, 0x0100000C


def code(path):
    d = path.read_bytes()
    if d[:4] == b'\xca\xfe\xba\xbe':  # Several processors in one file.
        for i in range(struct.unpack_from('>I', d, 4)[0]):
            cpu, _, offset, size, _ = struct.unpack_from('>5I', d, 8 + 20 * i)
            if cpu == ARM64: d = d[offset:offset + size]; break
    magic, cpu, _, _, commands = struct.unpack_from('<5I', d)
    if magic != 0xFEEDFACF or cpu != ARM64: sys.exit(f'{path}: not a 64-bit ARM library')
    at = 32
    for _ in range(commands):
        kind, length = struct.unpack_from('<2I', d, at)
        if kind == 0x19 and d[at + 8:at + 24].rstrip(b'\0') == b'__TEXT':
            for s in range(struct.unpack_from('<I', d, at + 64)[0]):
                p = at + 72 + 80 * s
                if d[p:p + 16].rstrip(b'\0') == b'__text':
                    size, offset = struct.unpack_from('<QI', d, p + 40)
                    return d[offset:offset + size]
        at += length
    sys.exit(f'{path}: no code found')


def all_of(app):
    found = {f.stem: f / f.stem for f in sorted((app / 'Frameworks').glob('*.framework'))}
    return ''.join(f'{n}={hashlib.sha256(code(p)).hexdigest()};' for n, p in found.items()).encode()


def main():
    what, app = sys.argv[1], pathlib.Path(sys.argv[2])
    want = all_of(app)
    if what == 'print':
        return print(want.decode().replace(';', '\n').strip())
    main_file = app / 'Runner'
    d = main_file.read_bytes()
    places = [m.start() for m in re.finditer(re.escape(MARK) + rb'(?=\0|[A-Za-z_])', d)]
    places = [p for p in places if d[p:p + SIZE].rstrip(b'\0').endswith((b':', b';'))]
    if len(places) != 1: sys.exit(f'expected one place for fingerprints, found {len(places)}')
    p = places[0] + len(MARK)
    if what == 'write':
        if len(want) >= SIZE - len(MARK): sys.exit('no room for the fingerprints')
        main_file.write_bytes(d[:p] + want.ljust(SIZE - len(MARK), b'\0') + d[p + SIZE - len(MARK):])
    elif d[p:p + SIZE - len(MARK)].rstrip(b'\0') != want:
        sys.exit('::error::The libraries do not match their fingerprints')


main()
