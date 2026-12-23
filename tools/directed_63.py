#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
"""Directed corner-case program for the stage-5 instructions (DIVD/DIVQ range and
sign boundaries, divide by zero, MULD extremes, SEXW, LDQ/STQ flags, bit ops on CC).
Writes <out>.bin / <out>.hex like gen_random.py and prints the stop PC.
Run with tools/lockstep_prog.sh <out>."""
import sys, random
out = sys.argv[1]
mem = bytearray(65536)
pc = 0xC000
def emit(bs):
    global pc
    for x in bs: mem[pc] = x & 0xFF; pc += 1
def w(v): v &= 0xFFFF; return [v >> 8, v & 0xFF]

emit([0x10, 0xCE] + w(0x6F00))          # LDS
emit([0x86, 0x20, 0x1F, 0x8B])           # DP = $20
emit([0x11, 0x3D, 0x01])                 # LDMD #1 (native)
# trap handler: clear /0 and IL, RTI
H = 0xE800
for i, x in enumerate([0x11, 0x3C, 0xC0, 0x7C, 0x10, 0x05, 0x3B]): mem[H + i] = x
mem[0xFFF0], mem[0xFFF1] = H >> 8, H & 0xFF

def cc(v): emit([0x1C, 0x00, 0x1A, v])   # ANDCC #0 ; ORCC #v  (sets every flag combination)

# DIVD: D / 8-bit, quotients around the 8-bit limits
divd = [(255, 1), (256, 1), (-256, 1), (-257, 1), (127, 1), (128, 1), (-128, 1), (-129, 1),
        (-32768, -1), (-32768, 1), (32767, -1), (32767, 127), (-32768, -128), (-32768, 127),
        (510, 2), (511, 2), (-512, 2), (-514, 2), (100, 0), (0, 5), (-1, 2), (1, -2), (-7, 2),
        (7, -2), (-7, -2), (254, -1), (255, -1), (256, -1), (257, -1), (-255, -1)]
for i, (a, b) in enumerate(divd):
    cc([0x00, 0x0F, 0x05, 0x0A][i % 4])
    emit([0xCC] + w(a)); emit([0x11, 0x8D, b & 0xFF])
    # memory form too (direct page operand)
    mem[0x2000 + i] = b & 0xFF
    emit([0xCC] + w(a)); emit([0x11, 0x9D, i])
# DIVQ: Q / 16-bit
divq = [(65535, 1), (65536, 1), (-65536, 1), (-65537, 1), (32767, 1), (32768, 1), (-32768, 1),
        (-32769, 1), (-2**31, -1), (-2**31, 1), (2**31 - 1, -1), (2**31 - 1, 32767),
        (-2**31, -32768), (-2**31, 32767), (131070, 2), (131071, 2), (-131072, 2), (-131074, 2),
        (12345678, 0), (0, 5), (-1, 2), (7, -2), (-7, -2), (65534, -1), (65535, -1), (65536, -1),
        (65537, -1), (-65535, -1), (1000000, 1000), (-1000000, 999), (2**30, 32768 - 65536)]
for i, (a, b) in enumerate(divq):
    cc([0x00, 0x0F, 0x05, 0x0A][i % 4])
    a &= 0xFFFFFFFF
    emit([0xCD, a >> 24, a >> 16, a >> 8, a])           # LDQ #
    emit([0x11, 0x8E] + w(b))
    mem[0x2040 + 2 * i], mem[0x2041 + 2 * i] = w(b)
    emit([0xCD, a >> 24, a >> 16, a >> 8, a])
    emit([0x11, 0xBE] + w(0x2040 + 2 * i))              # DIVQ extended
# MULD extremes
for i, (a, b) in enumerate([(0, 0), (-32768, -32768), (-32768, 32767), (32767, 32767), (-1, 1),
                            (-1, -1), (0, -5), (256, 256), (-256, 256), (12345, -321)]):
    cc([0x00, 0x0F][i % 2])
    emit([0xCC] + w(a)); emit([0x11, 0x8F] + w(b))
# SEXW / LDQ / STQ flags
for i, v in enumerate([0, 0x7FFF, 0x8000, 0xFFFF, 1]):
    cc([0x00, 0x0F][i % 2])
    emit([0x10, 0x86] + w(v)); emit([0x14])
for i, v in enumerate([0, 0x80000000, 0x00000001, 0x00010000, 0xFFFFFFFF, 0x7FFFFFFF]):
    cc([0x0F, 0x00][i % 2])
    emit([0xCD, v >> 24, v >> 16, v >> 8, v])
    emit([0x10, 0xDD, 0x80 + 4 * i])                    # STQ <
    emit([0xCC, 0x12, 0x34, 0x10, 0x86, 0x56, 0x78])    # trash Q
    emit([0x10, 0xDC, 0x80 + 4 * i])                    # LDQ <
# bit operations, all ops, all registers, every bit pair (memory = $55 / $AA)
mem[0x20F0], mem[0x20F1] = 0x55, 0xAA
R = random.Random(9)
for op in range(0x30, 0x38):
    for k in range(24):
        rr = R.randrange(3)
        dst = R.choice([0, 1, 2, 3, 5]) if rr == 0 and op != 0x37 else R.randrange(8)
        emit([0xCC, R.randrange(256), R.randrange(256)])
        cc(R.randrange(16))
        emit([0x11, op, (rr << 6) | (R.randrange(8) << 3) | dst, 0xF0 + (k & 1)])
        if op == 0x37: emit([0x96, 0xF0 + (k & 1)])     # LDA < : read back the stored bit
stop = pc
emit([0x20, 0xFE])
mem[0xFFFE], mem[0xFFFF] = 0xC0, 0x00
open(out + '.bin', 'wb').write(mem)
with open(out + '.hex', 'w') as f:
    for a in range(65536):
        if mem[a]: f.write('%04X %02X\n' % (a, mem[a]))
print('%04X' % stop)
