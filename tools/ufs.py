#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
"""ufs.py: read-only access to a UniFLEX file system in a disk image (PC side).

  ufs.py IMAGE info                 show the SIR (super block)
  ufs.py IMAGE ls [PATH]            list a directory
  ufs.py IMAGE get PATH [OUT]       copy a file out of the image
  options: -p N  partition start in 512-byte blocks (default 0)

On-disk layout (TSC UniFLEX): block 0 boot, block 1 SIR, blocks 2.. fdn list
(64-byte fdns, 8 per block, fdn 1 = root), 13 three-byte block addresses per
fdn: 10 direct, single, double, triple indirect (128 addresses per block).
Directory entries: 2-byte fdn number + 14-byte name.  Multi-byte values big-endian.
"""
import sys, struct

BS = 512

class UFS:
    def __init__(self, path, part=0):
        self.f = open(path, 'rb')
        self.part = part
        s = self.blk(1)
        self.sir = s
        self.sszfdn = struct.unpack('>H', s[16:18])[0]
        self.ssizfr = int.from_bytes(s[18:21], 'big')
        self.sfreec = int.from_bytes(s[21:24], 'big')
        self.sfname = s[26:40].split(b'\0')[0].decode('latin-1')
        self.spname = s[40:54].split(b'\0')[0].decode('latin-1')
        self.swpbg = int.from_bytes(s[60:63], 'big')
        self.swpsz = struct.unpack('>H', s[63:65])[0]

    def blk(self, n):
        self.f.seek((self.part + n) * BS)
        return self.f.read(BS)

    def fdn(self, n):
        b = self.blk(2 + (n - 1) // 8)
        o = ((n - 1) % 8) * 64
        d = b[o:o + 64]
        mode, acc, links = d[0], d[1], d[2]
        uid = struct.unpack('>H', d[3:5])[0]
        size = struct.unpack('>I', d[5:9])[0]
        addrs = [int.from_bytes(d[9 + 3 * i:12 + 3 * i], 'big') for i in range(13)]
        mtime = struct.unpack('>I', d[48:52])[0]
        return dict(mode=mode, acc=acc, links=links, uid=uid, size=size, addrs=addrs, mtime=mtime)

    def _ind(self, b, level):
        if b == 0:
            return [0] * (128 ** level)
        d = self.blk(b)
        a = [int.from_bytes(d[3 * i:3 * i + 3], 'big') for i in range(128)]
        if level == 1:
            return a
        out = []
        for x in a:
            out += self._ind(x, level - 1)
        return out

    def read(self, n):
        fd = self.fdn(n)
        size, a = fd['size'], fd['addrs']
        nb = (size + BS - 1) // BS
        blocks = a[:10]
        if nb > 10: blocks += self._ind(a[10], 1)
        if nb > 138: blocks += self._ind(a[11], 2)
        if nb > 138 + 128 * 128: blocks += self._ind(a[12], 3)
        data = b''.join(self.blk(b) if b else bytes(BS) for b in blocks[:nb])
        return data[:size]

    def dir(self, n):
        d = self.read(n)
        for i in range(0, len(d) - 15, 16):
            f = struct.unpack('>H', d[i:i + 2])[0]
            if f:
                yield f, d[i + 2:i + 16].split(b'\0')[0].decode('latin-1')

    def lookup(self, path):
        n = 1
        for part in [p for p in path.split('/') if p]:
            for f, name in self.dir(n):
                if name == part:
                    n = f
                    break
            else:
                raise FileNotFoundError(path)
        return n

def modestr(fd):
    m, a = fd['mode'], fd['acc']
    t = 'd' if m & 8 else 'b' if m & 2 else 'c' if m & 4 else '-'
    p = ''.join(c if a & bit else '-' for c, bit in
                (('r', 1), ('w', 2), ('x', 4), ('r', 8), ('w', 16), ('x', 32)))
    return t + p + ('s' if a & 64 else '-')

def main():
    args = sys.argv[1:]
    part = 0
    if '-p' in args:
        i = args.index('-p'); part = int(args[i + 1], 0); del args[i:i + 2]
    fs = UFS(args[0], part)
    cmd = args[1] if len(args) > 1 else 'info'
    if cmd == 'info':
        print(f"name '{fs.sfname}' pack '{fs.spname}'  blocks {fs.ssizfr}  free {fs.sfreec}  "
              f"fdn blocks {fs.sszfdn}  swap {fs.swpbg}+{fs.swpsz}")
    elif cmd == 'ls':
        n = fs.lookup(args[2] if len(args) > 2 else '/')
        for f, name in fs.dir(n):
            fd = fs.fdn(f)
            print(f"{f:6d} {modestr(fd)} {fd['links']:3d} {fd['uid']:5d} {fd['size']:8d}  {name}")
    elif cmd == 'get':
        data = fs.read(fs.lookup(args[2]))
        out = args[3] if len(args) > 3 else args[2].split('/')[-1]
        open(out, 'wb').write(data)
        print(f"{args[2]}: {len(data)} bytes -> {out}")

if __name__ == '__main__':
    main()
