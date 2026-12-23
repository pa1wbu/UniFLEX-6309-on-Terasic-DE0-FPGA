#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
"""ksym.py: map kernel addresses to the nearest symbol from a UniFLEX load map (uni.map)."""
import re, sys, bisect
def load(path):
    t = open(path, 'rb').read().decode('latin-1').replace('\r', ' ')
    t = t.split('External Symbol Table', 1)[1]
    syms = [(int(a, 16), n) for n, a in re.findall(r'(\S+)\s+([0-9A-F]{4})\b', t)]
    return sorted(s for s in syms if s[0] >= 0x5000 and s[0] < 0xB000)
def lookup(syms, a):
    i = bisect.bisect_right([s[0] for s in syms], a) - 1
    return f"{syms[i][1]}+{a - syms[i][0]:X}" if i >= 0 else "?"
if __name__ == '__main__':
    syms = load(sys.argv[1])
    for a in sys.argv[2:]:
        v = int(a, 0); print(f"{v:04X} {lookup(syms, v)}")
