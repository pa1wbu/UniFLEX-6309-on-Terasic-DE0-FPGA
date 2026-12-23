#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
"""Random instruction-sequence generator for lockstep testing cpu09h against the
VCC HD6309 reference (tools/reftrace).

Writes  <out>.bin  (64 KB image for reftrace, loaded at 0) and  <out>.hex
("AAAA DD" lines for tb_lockstep).  Program starts at $C000 via the reset vector
and ends in BRA * at the address printed on stdout (the stop PC).

Memory plan: code $C000-$EFFF, data/stack window $1000-$7FFF, console $FF00.
Instructions that change flow, touch DP, or have 6809/6309 differences
(mixed-size TFR/EXG, undefined opcodes/postbytes) are excluded or controlled.
"""
import random, sys

R = random.Random()
EVENTS = True

# ---- 6809 opcode table --------------------------------------------------
# entries: (prefix, opcode, mode, store) ; mode in inh, imm8, imm16, dir, idx, ext, pp(push/pull), tr(tfr/exg)
OPS = []
def add(pfx, op, mode, store=False): OPS.append((pfx, op, mode, store))

rmw = {0x0: 'NEG', 0x3: 'COM', 0x4: 'LSR', 0x6: 'ROR', 0x7: 'ASR', 0x8: 'ASL',
       0x9: 'ROL', 0xA: 'DEC', 0xC: 'INC', 0xD: 'TST', 0xF: 'CLR'}
for lo in rmw:
    add(0, 0x00 | lo, 'dir', lo != 0xD)
    add(0, 0x40 | lo, 'inh')
    add(0, 0x50 | lo, 'inh')
    add(0, 0x60 | lo, 'idx', lo != 0xD)
    add(0, 0x70 | lo, 'ext', lo != 0xD)
for op in (0x12, 0x19, 0x1D, 0x3A, 0x3D): add(0, op, 'inh')        # NOP DAA SEX ABX MUL
add(0, 0x1A, 'cc_or'); add(0, 0x1C, 'cc_and')
add(0, 0x1E, 'tr'); add(0, 0x1F, 'tr')
for op in (0x30, 0x31, 0x32, 0x33): add(0, op, 'lea')
for op in (0x34, 0x35, 0x36, 0x37): add(0, op, 'pp')
for base in (0x80, 0xC0):
    for lo in range(16):
        for mi, mode in enumerate(('imm', 'dir', 'idx', 'ext')):
            op = base | (mi << 4) | lo
            if lo == 0xD and base == 0x80: continue            # BSR/JSR
            if lo == 0x7 and mode == 'imm': continue            # STA/STB imm: illegal
            if lo in (0xD, 0xF) and base == 0xC0 and mode == 'imm': continue
            if lo == 0xF and base == 0x80 and mode == 'imm': continue
            store = lo == 0x7 or (lo == 0xF) or (base == 0xC0 and lo == 0xD)
            m = mode
            if mode == 'imm':
                m = 'imm16' if lo in (0x3, 0xC, 0xE) else 'imm8'
            if lo == 0xE and m == 'imm16':
                m = 'ldptr'                                      # LDX/LDU #: keep pointers safe
            add(0, op, m, store)
# page 2 / 3
for lo, st in ((0x3, False), (0xC, False), (0xE, False), (0xF, True)):
    for mi, mode in enumerate(('imm', 'dir', 'idx', 'ext')):
        if lo == 0xF and mode == 'imm': continue
        m = mode if mode != 'imm' else ('ldptr' if lo == 0xE else 'imm16')
        add(0x10, 0x80 | (mi << 4) | lo, m, st)                  # CMPD CMPY LDY STY
for lo, st in ((0xE, False), (0xF, True)):
    for mi, mode in enumerate(('imm', 'dir', 'idx', 'ext')):
        if lo == 0xF and mode == 'imm': continue
        m = mode if mode != 'imm' else 'ldsp'
        add(0x10, 0xC0 | (mi << 4) | lo, m, st)                  # LDS STS
for lo in (0x3, 0xC):
    for mi, mode in enumerate(('imm', 'dir', 'idx', 'ext')):
        add(0x11, 0x80 | (mi << 4) | lo, mode if mode != 'imm' else 'imm16')  # CMPU CMPS

# ---- HD6309 additions (enabled with the '6309' option) ---------------------
OPS63 = []
def add63(pfx, op, mode, store=False): OPS63.append((pfx, op, mode, store))
for lo in (0x0, 0x3, 0x4, 0x6, 0x7, 0x8, 0x9, 0xA, 0xC, 0xD, 0xF): add63(0x10, 0x40 | lo, 'inh')   # D
for lo in (0x3, 0x4, 0x6, 0x9, 0xA, 0xC, 0xD, 0xF): add63(0x10, 0x50 | lo, 'inh')                  # W
for lo in (0x3, 0xA, 0xC, 0xD, 0xF): add63(0x11, 0x40 | lo, 'inh'); add63(0x11, 0x50 | lo, 'inh')  # E F
for lo in (0x0, 0x1, 0x2, 0x4, 0x5, 0x6, 0x8, 0x9, 0xA, 0xB):            # SUBW CMPW SBCD ANDD BITD LDW EORD ADCD ORD ADDW
    for mi, mode in enumerate(('imm16', 'dir', 'idx', 'ext')):
        add63(0x10, 0x80 | (mi << 4) | lo, mode)
for mi, mode in enumerate(('dir', 'idx', 'ext')):
    add63(0x10, 0x97 + 0x10 * mi, mode, True)                              # STW
for base in (0x80, 0xC0):                                                  # E / F ops
    for lo in (0x0, 0x1, 0x6, 0xB):                                        # SUB CMP LD ADD
        for mi, mode in enumerate(('imm8', 'dir', 'idx', 'ext')):
            add63(0x11, base | (mi << 4) | lo, mode)
    for mi, mode in enumerate(('dir', 'idx', 'ext')):
        add63(0x11, base | ((mi + 1) << 4) | 0x7, mode, True)              # STE / STF
for op in (0x38, 0x39, 0x3A, 0x3B): add63(0x10, op, 'inh')                 # PSHSW PULSW PSHUW PULUW
add63(0, 0x1E, 'tr63'); add63(0, 0x1F, 'tr63')                             # TFR/EXG with W V E F 0
add63(0x11, 0x3C, 'imm8')                                                  # BITMD #
for op in range(0x30, 0x38): add63(0x10, op, 'rr')                         # ADDR .. CMPR
for op in range(0x38, 0x3C): add63(0x11, op, 'tfm')                        # TFM
for lo in (0x1, 0x2, 0x5, 0xB):                                            # OIM AIM EIM TIM
    add63(0, 0x00 | lo, 'xim_dir'); add63(0, 0x60 | lo, 'xim_idx', lo != 0xB); add63(0, 0x70 | lo, 'xim_ext')
# stage 5: SEXW, LDQ/STQ, MULD, DIVD/DIVQ, bit operations
add63(0, 0x14, 'inh')                                                      # SEXW
add63(0, 0xCD, 'imm32')                                                    # LDQ #
for mi, mode in enumerate(('dir', 'idx', 'ext')):
    add63(0x10, 0xDC + 0x10 * mi, mode)                                    # LDQ
    add63(0x10, 0xDD + 0x10 * mi, mode, True)                              # STQ
for lo, imm in ((0xD, 'imm8'), (0xE, 'imm16'), (0xF, 'imm16')):            # DIVD DIVQ MULD
    for mi, mode in enumerate((imm, 'dir', 'idx', 'ext')):
        add63(0x11, 0x80 | (mi << 4) | lo, mode)
for op in range(0x30, 0x38): add63(0x11, op, 'bitop', op == 0x37)          # BAND .. STBT
MODE6309 = False

def safe_addr():
    return R.randrange(0x1000, 0x7F00)

def idx_postbyte(store, no_s=False):
    """Return list of bytes for an indexed postbyte (+ offsets). Index regs are kept
    inside the data window by the generator, so small offsets stay safe."""
    rr = R.randrange(3 if no_s else 4) << 5
    kinds = ['n5', ',R+', ',R++', ',-R', ',--R', ',R', 'n8', 'n16s']
    if not store:
        kinds += ['A,R', 'B,R', 'n8pc', 'n16pc', '[n16]', '[,R]', '[n8,R]']
    if MODE6309:
        kinds += ['E,R', 'F,R', 'W,R', ',W', 'n16,W', ',W++', ',--W']
        if not store:
            kinds += ['[E,R]', '[F,R]', '[,W]', '[n16,W]', '[,W++]', '[,--W]']
    k = R.choice(kinds)
    # W used as a pointer: load it with a window address first (W,R: a small offset)
    def ldw(v): v &= 0xFFFF; return [0x10, 0x86, v >> 8, v & 0xFF]
    if k == 'E,R':  return [0x80 | rr | 0x7]
    if k == 'F,R':  return [0x80 | rr | 0xA]
    if k == '[E,R]': return [0x90 | rr | 0x7]
    if k == '[F,R]': return [0x90 | rr | 0xA]
    if k == 'W,R':  return ('W', ldw(R.randrange(-0x300, 0x300)), [0x80 | rr | 0xE])
    if k in (',W', 'n16,W', ',W++', ',--W', '[,W]', '[n16,W]', '[,W++]', '[,--W]'):
        pre = ldw(R.randrange(0x2000, 0x6000))
        base = {',W': 0x8F, 'n16,W': 0xAF, ',W++': 0xCF, ',--W': 0xEF,
                '[,W]': 0x90, '[n16,W]': 0xB0, '[,W++]': 0xD0, '[,--W]': 0xF0}[k]
        pb = [base]
        if 'n16' in k:
            off = R.randrange(-0x300, 0x300) & 0xFFFF; pb += [off >> 8, off & 0xFF]
        return ('W', pre, pb)
    if k == 'n5':   return [rr | R.randrange(32)]
    if k == ',R+':  return [0x80 | rr | 0x0]
    if k == ',R++': return [0x80 | rr | 0x1]
    if k == ',-R':  return [0x80 | rr | 0x2]
    if k == ',--R': return [0x80 | rr | 0x3]
    if k == ',R':   return [0x80 | rr | 0x4]
    if k == 'B,R':  return [0x80 | rr | 0x5]
    if k == 'A,R':  return [0x80 | rr | 0x6]
    if k == 'n8':   return [0x80 | rr | 0x8, R.randrange(256)]
    if k == 'n16s':
        off = R.randrange(-0x300, 0x300) & 0xFFFF
        return [0x80 | rr | 0x9, off >> 8, off & 0xFF]
    if k == 'n8pc': return [0x80 | 0xC, R.randrange(256)]
    if k == 'n16pc':
        off = R.randrange(-0x400, 0x400) & 0xFFFF
        return [0x80 | 0xD, off >> 8, off & 0xFF]
    if k == '[n16]':
        a = safe_addr(); return [0x9F, a >> 8, a & 0xFF]
    if k == '[,R]':  return [0x90 | rr | 0x4]
    if k == '[n8,R]': return [0x90 | rr | 0x8, R.randrange(256)]

def gen_inst(no_s=False):
    while True:
        pfx, op, mode, store = R.choice(OPS63 if (MODE6309 and R.random() < 0.4) else OPS)
        if no_s and pfx == 0x10 and op in (0x38, 0x39): continue      # PSHSW/PULSW move S
        if no_s and (mode in ('pp', 'ldsp') or op == 0x32 or (mode == 'tr' and op == 0x1E)):
            continue
        break
    b = ([pfx] if pfx else []) + [op]
    if mode == 'inh': pass
    elif mode == 'imm8': b.append(R.randrange(256))
    elif mode == 'imm16': v = R.randrange(65536); b += [v >> 8, v & 0xFF]
    elif mode in ('ldptr', 'ldsp'):
        v = R.randrange(0x2000, 0x7000); b += [v >> 8, v & 0xFF]
    elif mode == 'dir': b.append(R.randrange(256))
    elif mode == 'ext': a = safe_addr(); b += [a >> 8, a & 0xFF]
    elif mode == 'idx':
        p = idx_postbyte(store, no_s)
        if isinstance(p, tuple): b[:0] = p[1]; p = p[2]
        b += p
    elif mode == 'imm32': b += [R.randrange(256) for _ in range(4)]
    elif mode == 'bitop':
        rr = R.randrange(3)
        dst = R.choice([0, 1, 2, 3, 5]) if rr == 0 and op != 0x37 else R.randrange(8)   # CC: leave E, F, I alone
        b += [(rr << 6) | (R.randrange(8) << 3) | dst, R.randrange(256)]
    elif mode == 'lea':
        # keep LEA results small-offset so pointers stay in the window
        rr = R.randrange(3 if no_s else 4) << 5
        b += R.choice([[rr | R.randrange(32)], [0x80 | rr | 0x8, R.randrange(256)],
                       [0x80 | rr | 0x4], [0x80 | rr | 0x0], [0x80 | rr | 0x3]])
    elif mode == 'cc_or':  b.append(R.choice([0x01, 0x02, 0x04, 0x08, 0x20, 0x0F, 0x50, 0x80]))
    elif mode == 'cc_and': b.append(R.choice([0xFE, 0xFD, 0xFB, 0xF7, 0xDF, 0xF0, 0xAF, 0x7F]))
    elif mode == 'tr':
        # same-size pairs only, no PC, no DP (DP is fixed for safe direct addressing)
        r16 = [0, 1, 2, 3, 4]       # D X Y U S
        r8 = [8, 9, 10]             # A B CC
        grp = r16 if R.random() < 0.6 else r8
        s, d = R.choice(grp), R.choice(grp)
        if op == 0x1F and d == 4: d = R.choice([1, 2, 3])   # TFR to S: avoid wild stack
        if op == 0x1E and 4 in (s, d) and grp is r16: s, d = 1, 2
        b.append((s << 4) | d)
    elif mode == 'tr63':
        r16 = [0, 1, 2, 3, 6, 7, 12]      # D X Y U W V 0
        r8 = [8, 9, 10, 14, 15, 13]       # A B CC E F 0
        grp = r16 if R.random() < 0.6 else r8
        s_, d = R.choice(grp), R.choice(grp)
        b.append((s_ << 4) | d)
    elif mode == 'rr':
        if R.random() < 0.6:
            src = R.choice([0, 1, 2, 3, 4, 6, 7, 12]); dst = R.choice([0, 1, 2, 3, 6, 7])
        else:
            src = R.choice([8, 9, 10, 11, 14, 15, 13]); dst = R.choice([8, 9, 14, 15])
        b.append((src << 4) | dst)
    elif mode == 'tfm':
        n = R.randrange(0, 24)
        src, dst = R.choice([1, 2, 3]), R.choice([1, 2, 3])        # X Y U (D may point at the test registers)
        pre = [0x10, 0x86, 0, n]                                   # LDW #n first
        # keep both pointers in the data window: a wild pointer walking over the $FF0x
        # interrupt-test registers makes the result depend on the harness's interrupt timing
        ldr = {1: [0x8E], 2: [0x10, 0x8E], 3: [0xCE]}
        for r in sorted({src, dst}):
            v = R.randrange(0x2000, 0x6000); pre += ldr[r] + [v >> 8, v & 0xFF]
        b[:0] = pre
        b.append((src << 4) | dst)
    elif mode == 'xim_dir': b += [R.randrange(256), R.randrange(256)]
    elif mode == 'xim_ext': a = safe_addr(); b += [R.randrange(256), a >> 8, a & 0xFF]
    elif mode == 'xim_idx':
        p = idx_postbyte(store, no_s)
        if isinstance(p, tuple): b[:0] = p[1]; p = p[2]
        b += [R.randrange(256)] + p
    elif mode == 'pp':
        m = R.randrange(256) & 0x7F                          # never PC
        if op in (0x34, 0x35): m &= ~0x08 & 0xFF if R.random() < 0.0 else m
        m &= 0xF7                                            # never DP
        if op in (0x35,):  m &= 0xBF if R.random() < 0.5 else 0xFF   # PULS U sometimes
        if op in (0x37,):  m &= 0xBF                         # PULU S: never (wild stack)
        b.append(m)
    return b

def build(seed, n_inst, out):
    R.seed(seed)
    mem = bytearray(65536)
    for a in range(0x1000, 0x8000): mem[a] = R.randrange(256)      # random data window
    pc = 0xC000
    def emit(bs):
        nonlocal pc
        for x in bs: mem[pc] = x; pc += 1
    # init: DP=$20, pointers in the data window, random A/B/CC
    emit([0x10, 0xCE, 0x6F, 0x00])                 # LDS #$6F00
    emit([0xCE, 0x50, 0x00])                       # LDU #$5000
    emit([0x8E, 0x30, 0x00])                       # LDX #$3000
    emit([0x10, 0x8E, 0x40, 0x00])                 # LDY #$4000
    emit([0x86, 0x20, 0x1F, 0x8B])                 # LDA #$20 ; TFR A,DP
    emit([0xCC, R.randrange(256), R.randrange(256)])  # LDD #rnd
    emit([0x1C, R.randrange(256) & 0xAF | 0x50])   # ANDCC: random flags, keep I,F set
    if MODE6309:
        emit([0x10, 0x86, R.randrange(256), R.randrange(256)])   # LDW #rnd
        emit([0x11, 0x3D, R.randrange(4)])                         # LDMD #rnd (NM, FM)
    SUB = 0xE000                                  # 8 subroutines, $20 apart
    TAB = 0xE700                                  # pointer table for JSR [n16]
    def put(addr, bs):
        for i, x in enumerate(bs): mem[addr + i] = x
    for k in range(8):
        a = SUB + 0x20 * k
        body = []
        for _ in range(R.randrange(4)): body += gen_inst(no_s=True)
        body = body[:0x18]
        if k & 1: code = [0x34, 0x06] + body + [0x35, 0x86]   # PSHS A,B ... PULS A,B,PC
        else:     code = body + [0x39]                        # ... RTS
        if len(code) > 0x20: code = [0x39]
        put(a, code); put(TAB + 2 * k, [a >> 8, a & 0xFF])
    H = 0xE800
    handlers = {                                  # vector: handler code
        0xFFFA: [0x7C, 0x10, 0x00, 0x3B],                     # SWI : INC $1000 ; RTI
        0xFFF4: [0x7C, 0x10, 0x01, 0x3B],                     # SWI2: INC $1001 ; RTI
        0xFFF2: [0x7C, 0x10, 0x02, 0x3B],                     # SWI3: INC $1002 ; RTI
        0xFFF8: [0xB7, 0xFF, 0x02, 0x7C, 0x10, 0x03, 0x3B],   # IRQ : STA $FF02 ; INC $1003 ; RTI
        0xFFF6: [0xB7, 0xFF, 0x04, 0xC6, 0x77, 0x3B],         # FIRQ: STA $FF04 ; LDB #$77 ; RTI
        0xFFFC: [0xB7, 0xFF, 0x06, 0x7C, 0x10, 0x04, 0x3B],   # NMI : STA $FF06 ; INC $1004 ; RTI
        0xFFF0: [0x11, 0x3C, 0xC0, 0x7C, 0x10, 0x05, 0x3B],   # TRAP: BITMD #$C0 ; INC $1005 ; RTI
    }
    for i, (v, code) in enumerate(handlers.items()):
        a = H + 0x20 * i; put(a, code); mem[v] = a >> 8; mem[v + 1] = a & 0xFF
    def event():
        ev = ['bra', 'bra', 'lbra', 'call', 'call', 'swi', 'irq', 'firq', 'nmi', 'cwai', 'sync']
        if MODE6309: ev += ['ldmd', 'trap']
        e = R.choice(ev)
        if e == 'bra':
            nxt = gen_inst(); emit([0x20 + R.randrange(16), len(nxt)]); emit(nxt)
        elif e == 'lbra':
            nxt = gen_inst(); o = len(nxt)
            if R.random() < 0.3: emit([0x16, 0, o])
            else: emit([0x10, 0x21 + R.randrange(15), 0, o])      # $1020 traps on a 6309
            emit(nxt)
        elif e == 'call':
            k = R.randrange(8); a = SUB + 0x20 * k
            how = R.randrange(3)
            if how == 0: emit([0xBD, a >> 8, a & 0xFF])                       # JSR ext
            elif how == 1:                                                    # LBSR
                off = (a - (pc + 3)) & 0xFFFF; emit([0x17, off >> 8, off & 0xFF])
            else: t = TAB + 2 * k; emit([0xAD, 0x9F, t >> 8, t & 0xFF])       # JSR [n16]
        elif e == 'swi':  emit(R.choice([[0x3F], [0x10, 0x3F], [0x11, 0x3F]]))
        elif e == 'irq':  emit([0x1C, 0xEF, 0xB7, 0xFF, 0x01])               # ANDCC #$EF ; STA $FF01
        elif e == 'firq': emit([0x1C, 0xBF, 0xB7, 0xFF, 0x03])               # ANDCC #$BF ; STA $FF03
        elif e == 'nmi':  emit([0xB7, 0xFF, 0x05])                           # STA $FF05
        elif e == 'cwai': emit([0x1A, 0x10, 0xB7, 0xFF, 0x01, 0x3C, 0xEF])   # ORCC #$10; STA $FF01; CWAI #$EF
        elif e == 'sync': emit([0x1A, 0x10, 0xB7, 0xFF, 0x01, 0x13, 0x1C, 0xEF]) # ...; SYNC; ANDCC #$EF
        elif e == 'ldmd': emit([0x11, 0x3D, R.randrange(4)])                 # LDMD #0..3
        elif e == 'trap': emit([0x10, 0x00])                                 # illegal: trap to $FFF0
    for _ in range(n_inst):
        if EVENTS and R.random() < 0.15: event()
        else: emit(gen_inst())
    stop = pc
    emit([0x20, 0xFE])                             # BRA *
    mem[0xFFFE] = 0xC0; mem[0xFFFF] = 0x00
    open(out + '.bin', 'wb').write(mem)
    with open(out + '.hex', 'w') as f:
        for a in range(65536):
            if mem[a]: f.write('%04X %02X\n' % (a, mem[a]))
    return stop

if __name__ == '__main__':
    seed, n, out = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
    for opt in sys.argv[4:]:
        if opt == 'noevents': EVENTS = False
        if opt == '6309': MODE6309 = True
    print('%04X' % build(seed, n, out))
